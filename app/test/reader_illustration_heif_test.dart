import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/wic_heif_decoder.dart';
import 'package:fqapp/widgets/reader/heif_illustration_provider.dart';

/// Builds a minimal ISO base media header: size + 'ftyp' + major brand +
/// minor version + the remaining compatible brands.
Uint8List heifHeader(List<String> brands) {
  final major = brands.isEmpty ? 'mif1' : brands.first;
  final bytes = <int>[
    0, 0, 0, 0, // size, patched below
    0x66, 0x74, 0x79, 0x70, // 'ftyp'
    ...major.codeUnits,
    0, 0, 0, 0, // minor version
    for (final brand in brands.skip(1)) ...brand.codeUnits,
    0, 0, 0, 0, // padding so the box clears the 16-byte minimum
  ];
  final size = bytes.length;
  bytes[0] = (size >> 24) & 0xFF;
  bytes[1] = (size >> 16) & 0xFF;
  bytes[2] = (size >> 8) & 0xFF;
  bytes[3] = size & 0xFF;
  return Uint8List.fromList(bytes);
}

/// 1x1 opaque PNG, original and redistributable: the bridge's real output
/// format, so the test decodes through the same engine path production uses.
final Uint8List _solidPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
  0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
  0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ImageProvider keys are global; the same URL in two tests would otherwise
  // reuse the first decoded frame instead of running the decoder again.
  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  group('looksLikeHeif', () {
    test('accepts HEVC HEIF brands', () {
      expect(looksLikeHeif(heifHeader(['heic'])), isTrue);
      expect(looksLikeHeif(heifHeader(['heix', 'mif1'])), isTrue);
      expect(looksLikeHeif(heifHeader(['mif1', 'heic'])), isTrue);
      expect(looksLikeHeif(heifHeader(['hevm'])), isTrue);
    });

    test('rejects AVIF even though it shares the container', () {
      expect(looksLikeHeif(heifHeader(['avif'])), isFalse);
      expect(looksLikeHeif(heifHeader(['avif', 'heic'])), isFalse);
      expect(looksLikeHeif(heifHeader(['mif1', 'avif'])), isFalse);
    });

    test('rejects MP4 video and other ISO BMFF', () {
      expect(looksLikeHeif(heifHeader(['isom', 'mp41'])), isFalse);
      expect(looksLikeHeif(heifHeader(['qt  '])), isFalse);
    });

    test('rejects JPEG, PNG and truncated payloads', () {
      expect(
        looksLikeHeif(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        isFalse,
      );
      expect(looksLikeHeif(_solidPng), isFalse);
      // Right magic, too short to be a header.
      expect(looksLikeHeif(Uint8List.fromList([0, 0, 0, 16, 0x66])), isFalse);
    });

    test('rejects an ftyp box that overruns the buffer', () {
      final bytes = heifHeader(['heic']);
      bytes[0] = 0x7F;
      expect(looksLikeHeif(bytes), isFalse);
    });
  });

  group('isHeifUrl', () {
    test('matches .heic and .heif paths with signatures', () {
      expect(
        isHeifUrl('https://cdn.test/a/b~tplv-x-jpeg.heic?x-expires=1&sig=2'),
        isTrue,
      );
      expect(isHeifUrl('https://cdn.test/a/b.HEIF'), isTrue);
    });

    test('ignores ordinary image URLs', () {
      expect(isHeifUrl('https://cdn.test/a/b.jpg'), isFalse);
      expect(isHeifUrl('https://cdn.test/a/b.png?x=.heic'), isFalse);
      expect(isHeifUrl('https://cdn.test/heic'), isFalse);
    });
  });

  group('Windows HEIF bridge errors', () {
    const channel = MethodChannel('fqapp/heic_images');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    for (final code in ['image_too_large', 'invalid_image', 'busy']) {
      test('$code keeps the downloaded bytes', () async {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: code);
        });
        await expectLater(
          WicHeifDecoder.decodePng(heifHeader(['heic'])),
          throwsA(
            isA<ReaderImageFailure>().having(
              (failure) => failure.retryable,
              'retryable',
              isFalse,
            ),
          ),
        );
      });
    }
  });

  group('loadCachedIllustrationBytes', () {
    test('reads an existing file without touching the network', () async {
      final cache = _CountingCache(_solidPng);
      // A file the cache already has, whose validity has expired.
      cache.seed('https://example.test/old.heic');

      final bytes = await loadCachedIllustrationBytes(
        'https://example.test/old.heic',
        cache: cache,
      );

      expect(bytes, _solidPng);
      expect(cache.networkReads, 0, reason: '已有文件不应先走网络');
      expect(cache.cachedReads, 1);
    });

    test('falls back to the network only when nothing is cached', () async {
      final cache = _CountingCache(_solidPng);

      final bytes = await loadCachedIllustrationBytes(
        'https://example.test/fresh.heic',
        cache: cache,
      );

      expect(bytes, _solidPng);
      expect(cache.networkReads, 1);
    });
  });

  group('HeifIllustrationProvider', () {
    testWidgets('decodes HEIF through the injected decoder', (tester) async {
      await tester.runAsync(() async {
        var decodeCalls = 0;
        final provider = HeifIllustrationProvider(
          'https://example.test/chapter.heic',
          loader: (_) async => heifHeader(['heic']),
          decoder: (bytes, width, height) async {
            decodeCalls++;
            expect(width, 2048);
            expect(height, 4096);
            return _solidPng;
          },
        );

        final info = await _resolve(provider);
        expect(decodeCalls, 1);
        expect(info.image.width, 1);
        expect(info.image.height, 1);
        info.dispose();
      });
    });

    testWidgets('falls back to the engine when .heic is really a JPEG', (
      tester,
    ) async {
      await tester.runAsync(() async {
        var decodeCalls = 0;
        final provider = HeifIllustrationProvider(
          'https://example.test/jpeg-named.heic',
          loader: (_) async => _solidPng,
          decoder: (bytes, width, height) async {
            decodeCalls++;
            return _solidPng;
          },
        );

        final info = await _resolve(provider);
        expect(decodeCalls, 0, reason: '非 HEIF 不应进 WIC 通道');
        expect(info.image.width, 1);
        info.dispose();
      });
    });

    testWidgets('a decoder refusal surfaces as a non-retryable failure', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final provider = HeifIllustrationProvider(
          'https://example.test/chapter.heic',
          loader: (_) async => heifHeader(['heic']),
          decoder: (bytes, width, height) async =>
              throw const ReaderImageFailure(
                heifUnavailableMessage,
                retryable: false,
              ),
        );

        await expectLater(
          _resolve(provider),
          throwsA(
            isA<ReaderImageFailure>()
                .having((f) => f.retryable, 'retryable', isFalse)
                .having((f) => f.message, 'message', heifUnavailableMessage),
          ),
        );
      });
    });

    test('same URL and caps share one cache key', () {
      const a = HeifIllustrationProvider('https://x.test/a.heic');
      const b = HeifIllustrationProvider('https://x.test/a.heic');
      const c = HeifIllustrationProvider(
        'https://x.test/a.heic',
        maxWidth: 100,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });
}

Future<ImageInfo> _resolve(ImageProvider<Object> provider) {
  final stream = provider.resolve(ImageConfiguration.empty);
  final completer = Completer<ImageInfo>();
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!completer.isCompleted) completer.complete(info);
      stream.removeListener(listener);
    },
    onError: (Object error, StackTrace? stack) {
      if (!completer.isCompleted) {
        completer.completeError(error, stack ?? StackTrace.current);
      }
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

/// Cache double that counts network reads and can serve a pre-seeded, already
/// expired entry — the case where a HEIC illustration is on disk but its URL
/// signature has lapsed.
class _CountingCache implements HeifCache {
  _CountingCache(this.bytes);

  final Uint8List bytes;
  var networkReads = 0;
  var cachedReads = 0;
  var _seeded = false;

  void seed(String url) => _seeded = true;

  @override
  Future<Uint8List?> readCached(String url) async {
    cachedReads++;
    return _seeded ? bytes : null;
  }

  @override
  Future<Uint8List> fetchAndRead(String url) async {
    networkReads++;
    return bytes;
  }
}
