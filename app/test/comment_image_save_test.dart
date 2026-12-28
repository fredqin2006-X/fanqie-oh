import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/comment_image_saver.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';

import 'support/flutter_test_compat.dart';

Future<Uint8List> Function(String url) _memoryBytesLoader(
  Map<String, Uint8List> blobs,
) => (url) async {
  final bytes = blobs[url];
  if (bytes == null) throw HttpException('404', uri: Uri.parse(url));
  return bytes;
};

class _FailingCacheManager extends Fake implements BaseCacheManager {
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => throw StateError('cache db unavailable');
}

class _FakeGallerySink implements ImageGallerySink {
  final List<({String fileName, Uint8List bytes, DetectedImageFormat format})>
  calls = [];
  ImageSaveException? error;
  bool isPublic = true;

  @override
  Future<SavedImageResult> saveImage({
    required String fileName,
    required Uint8List bytes,
    required DetectedImageFormat format,
  }) async {
    if (error != null) throw error!;
    calls.add((fileName: fileName, bytes: bytes, format: format));
    return SavedImageResult(
      path: '/storage/emulated/0/Pictures/什锦铺/$fileName',
      isPublic: isPublic,
      format: format,
      uri: 'content://media/external/images/media/42',
    );
  }
}

Uint8List _minimalPng() => Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  ),
);

Uint8List _minimalGif() => Uint8List.fromList(
  base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'),
);

Uint8List _animatedWebpHeader() => Uint8List.fromList(<int>[
  ...('RIFF'.codeUnits),
  0x20,
  0x00,
  0x00,
  0x00,
  ...('WEBP'.codeUnits),
  ...('VP8X'.codeUnits),
  0x0A,
  0x00,
  0x00,
  0x00,
  0x02, // animation flag bit
  0x00,
  0x00,
  0x00,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('detectImageFormat & filename generation', () {
    test('detects static and animated image formats from magic bytes', () {
      expect(
        detectImageFormat(_minimalPng()),
        const DetectedImageFormat(extension: 'png', mimeType: 'image/png'),
      );
      expect(
        detectImageFormat(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]),
        ),
        const DetectedImageFormat(extension: 'jpg', mimeType: 'image/jpeg'),
      );
      expect(
        detectImageFormat(_minimalGif()),
        const DetectedImageFormat(
          extension: 'gif',
          mimeType: 'image/gif',
          animated: true,
        ),
      );
      expect(
        detectImageFormat(_animatedWebpHeader()),
        const DetectedImageFormat(
          extension: 'webp',
          mimeType: 'image/webp',
          animated: true,
        ),
      );
      expect(
        detectImageFormat(
          Uint8List.fromList([
            ...'RIFF'.codeUnits,
            0x10,
            0,
            0,
            0,
            ...'WEBP'.codeUnits,
            ...'VP8 '.codeUnits,
          ]),
        ),
        const DetectedImageFormat(
          extension: 'webp',
          mimeType: 'image/webp',
          animated: false,
        ),
      );
      expect(
        detectImageFormat(
          Uint8List.fromList([
            0,
            0,
            0,
            0x18,
            ...'ftyp'.codeUnits,
            ...'heic'.codeUnits,
            0,
            0,
            0,
            0,
            ...'mif1'.codeUnits,
            ...'heic'.codeUnits,
          ]),
        ),
        const DetectedImageFormat(extension: 'heic', mimeType: 'image/heic'),
      );
      expect(
        detectImageFormat(
          Uint8List.fromList([
            0,
            0,
            0,
            0x18,
            ...'ftyp'.codeUnits,
            ...'avif'.codeUnits,
            0,
            0,
            0,
            0,
            ...'mif1'.codeUnits,
            ...'avif'.codeUnits,
          ]),
        ),
        const DetectedImageFormat(extension: 'avif', mimeType: 'image/avif'),
      );
    });

    test('rejects HTML and JSON error payloads even with .jpg URL suffix', () {
      expect(
        detectImageFormat(
          Uint8List.fromList(utf8.encode('<html>403 Forbidden</html>')),
          urlHint: 'https://cdn.example/pic.jpg',
        ),
        isNull,
      );
      expect(
        detectImageFormat(
          Uint8List.fromList(utf8.encode('{"error":"denied"}')),
          urlHint: 'https://cdn.example/pic.webp',
        ),
        isNull,
      );
    });

    test('builds deterministic safe filenames with sniffed extension', () {
      final name = buildCommentImageFileName(
        url: 'https://cdn.example/path/foo~tplv.image?sig=1',
        format: const DetectedImageFormat(
          extension: 'webp',
          mimeType: 'image/webp',
          animated: true,
        ),
        now: DateTime(2026, 12, 9, 4, 15, 7),
      );
      expect(name, startsWith('fqapp_comment_20261209_041507_'));
      expect(name, endsWith('.webp'));
    });
  });

  group('CommentImageSaver & PlatformImageGallerySink', () {
    test(
      'saves cached animated GIF bytes verbatim with image/gif MIME',
      () async {
        final gifBytes = _minimalGif();
        const url = 'https://cdn.example/anim~tplv-001.image';
        final sink = _FakeGallerySink();
        final saver = CommentImageSaver(
          bytesLoader: _memoryBytesLoader({url: gifBytes}),
          sink: sink,
          clock: () => DateTime(2026, 12, 9, 4, 20, 0),
        );

        final saved = await saver.saveUrl(url);
        expect(sink.calls, hasLength(1));
        expect(sink.calls.single.bytes, gifBytes);
        expect(sink.calls.single.format.mimeType, 'image/gif');
        expect(sink.calls.single.fileName, endsWith('.gif'));
        expect(saved.format.animated, isTrue);
      },
    );

    test('falls back to direct HTTP when PosterCache fails', () async {
      final png = _minimalPng();
      final sink = _FakeGallerySink();
      final saver = CommentImageSaver(
        cacheManager: _FailingCacheManager(),
        httpClient: MockClient((_) async => http.Response.bytes(png, 200)),
        sink: sink,
        clock: () => DateTime(2026, 12, 9, 5, 0, 0),
      );
      final saved = await saver.saveUrl('https://cdn.example/fallback.image');
      expect(sink.calls, hasLength(1));
      expect(sink.calls.single.bytes, png);
      expect(saved.format.extension, 'png');
    });

    test('rejects non-http URLs cleanly', () async {
      final saver = CommentImageSaver(
        bytesLoader: _memoryBytesLoader(const {}),
        sink: _FakeGallerySink(),
      );
      await expectLater(
        saver.saveUrl('file:///etc/passwd'),
        throwsA(isA<ImageSaveException>()),
      );
    });

    test(
      'PlatformImageGallerySink sends saveImage over fqapp/downloads',
      () async {
        const channel = MethodChannel('fqapp/downloads');
        MethodCall? received;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          received = call;
          return <String, dynamic>{
            'path': '/storage/emulated/0/Pictures/什锦铺/test.png',
            'uri': 'content://media/external/images/media/99',
            'public': true,
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final result = await const PlatformImageGallerySink().saveImage(
          fileName: 'test.png',
          bytes: _minimalPng(),
          format: const DetectedImageFormat(
            extension: 'png',
            mimeType: 'image/png',
          ),
        );
        expect(received?.method, 'saveImage');
        final args = received!.arguments as Map;
        expect(args['fileName'], 'test.png');
        expect(args['mimeType'], 'image/png');
        expect(args['bytes'], _minimalPng());
        expect(result.isPublic, isTrue);
        expect(result.uri, 'content://media/external/images/media/99');
      },
    );
  });

  group('CommentImages long-press & fullscreen save UI', () {
    testWidgets(
      'long-press pops 保存图片 sheet and saves on Android; fullscreen exposes save button',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const url = 'https://cdn.example/photo.png';
        final sink = _FakeGallerySink();
        final saver = CommentImageSaver(
          bytesLoader: _memoryBytesLoader({url: _minimalPng()}),
          sink: sink,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CommentImages(imageUrls: const [url], imageSaver: saver),
            ),
          ),
        );
        await tester.pump();

        // 1) Long-press thumbnail -> 「保存图片」 bottom sheet -> save
        await tester.longPress(find.byType(ReaderIllustration));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('comment-image-save-action')),
          findsOneWidget,
        );
        expect(find.text('保存图片'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('comment-image-save-action')),
        );
        await tester.pumpAndSettle();
        expect(sink.calls, hasLength(1));
        expect(find.text('已保存到系统相册'), findsOneWidget);

        // 2) Tap thumbnail -> fullscreen viewer -> top-right save button
        await tester.tap(find.byType(ReaderIllustration));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reader-illustration-viewer')),
          findsOneWidget,
        );
        expect(find.text('评论配图'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('illustration-fullscreen-save')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('illustration-fullscreen-save')),
        );
        await tester.pumpAndSettle();
        expect(sink.calls, hasLength(2));

        // 3) Long-press inside fullscreen viewer also pops 「保存图片」
        await tester.longPress(
          find.byKey(const ValueKey('reader-illustration-viewer')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('comment-image-save-action')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('comment-image-save-action')),
        );
        await tester.pumpAndSettle();
        expect(sink.calls, hasLength(3));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('桌面切图后工具栏和右键都保存当前图，不影响其他评论区', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final requests = <String>[];
      final saver = CommentImageSaver(
        bytesLoader: (url) async {
          requests.add(url);
          return _minimalPng();
        },
        sink: _FakeGallerySink(),
      );
      const urls = [
        'https://example.invalid/a.png',
        'https://example.invalid/b.png',
      ];
      Future<void> open({required bool enabled}) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CommentImages(
                imageUrls: urls,
                imageSaver: saver,
                desktopGallery: enabled,
              ),
            ),
          ),
        );
        await t.pump();
        await t.tap(find.byType(ReaderIllustration).first);
        await t.pumpAndSettle();
      }

      final next = find.byKey(const Key('comment-gallery-next'));
      await open(enabled: false);
      expect(next, findsNothing);
      await t.tap(find.byTooltip('关闭插图'));
      await t.pumpAndSettle();
      await open(enabled: true);
      await t.tap(next);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('illustration-fullscreen-save')));
      await t.pumpAndSettle();
      expect(requests, [urls[1]]);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      await t.tap(
        find.byKey(const Key('reader-illustration-viewer')),
        buttons: kSecondaryMouseButton,
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('comment-image-save-action')));
      await t.pumpAndSettle();
      expect(requests, [urls[1], urls[0]]);
      await t.pumpWidget(const SizedBox.shrink());
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('$platform 段评沿用单图查看器', (t) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await t.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: CommentImages(
                imageUrls: [
                  'https://example.invalid/a',
                  'https://example.invalid/b',
                ],
                desktopGallery: true,
              ),
            ),
          ),
        );
        await t.tap(find.byType(ReaderIllustration).last);
        await t.pumpAndSettle();
        expect(find.byKey(const Key('comment-gallery-next')), findsNothing);
        expect(
          find.byKey(const Key('illustration-fullscreen-save')),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('save failure shows error message and cancel stays silent', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const url = 'https://cdn.example/photo2.png';
      final sink = _FakeGallerySink()
        ..error = const ImageSaveException('写入相册被拒绝');
      final saver = CommentImageSaver(
        bytesLoader: _memoryBytesLoader({url: _minimalPng()}),
        sink: sink,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CommentImages(imageUrls: const [url], imageSaver: saver),
          ),
        ),
      );
      await tester.pump();

      await tester.longPress(find.byType(ReaderIllustration));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comment-image-save-action')));
      await tester.pumpAndSettle();
      expect(find.text('保存失败：写入相册被拒绝'), findsOneWidget);

      // Wait for the previous SnackBar to dismiss before verifying cancel is silent.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Cancelled exception must not surface an error banner.
      sink.error = const ImageSaveException('已取消保存', cancelled: true);
      await tester.tap(find.byType(ReaderIllustration));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('illustration-fullscreen-save')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('保存失败'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'chapter ReaderIllustration defaults allowSave=false (no save button)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ReaderIllustration(
                image: const ChapterImage(
                  url: 'https://cdn.example/ch.png',
                  alt: '插图',
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.longPress(find.byType(ReaderIllustration));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('comment-image-save-action')),
          findsNothing,
        );

        await tester.tap(find.byType(ReaderIllustration));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('illustration-fullscreen-save')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
