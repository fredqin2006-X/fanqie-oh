import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import 'chapter_offline_images.dart';
import 'wic_heif_decoder.dart';

Future<Uint8List> downloadChapterIllustration(
  http.Client client,
  String url, {
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 30),
  Duration chunkTimeout = const Duration(seconds: 30),
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException('插图地址无效');
  }
  final abort = Completer<void>();
  final deadline = Timer(timeout, () {
    if (!abort.isCompleted) abort.complete();
  });
  const limit = ChapterOfflineImages.maxImageBytes;
  try {
    final pending = client.send(
      http.AbortableRequest('GET', uri, abortTrigger: abort.future)
        ..headers.addAll(headers),
    );
    final http.StreamedResponse response;
    try {
      response = await pending.timeout(
        timeout,
        onTimeout: () {
          if (!abort.isCompleted) abort.complete();
          // Drain/cancel late responses from clients that ignore abortTrigger
          // or stalled during TCP connect before abortTrigger was attached.
          unawaited(
            pending.then(
              (lateResponse) => lateResponse.stream.listen((_) {}).cancel(),
              onError: (_, _) {},
            ),
          );
          throw TimeoutException('插图下载超时', timeout);
        },
      );
    } on http.RequestAbortedException {
      if (abort.isCompleted) {
        throw TimeoutException('插图下载超时', timeout);
      }
      rethrow;
    }
    if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
      await response.stream.listen((_) {}).cancel();
      throw const FormatException('插图下载失败或超过大小上限');
    }
    final data = BytesBuilder(copy: false);
    final chunks = response.stream.timeout(
      chunkTimeout,
      onTimeout: (sink) {
        sink.addError(TimeoutException('插图传输超时', chunkTimeout));
        sink.close();
        if (!abort.isCompleted) abort.complete();
      },
    );
    await for (final chunk in chunks) {
      if (data.length + chunk.length > limit) {
        throw const FormatException('插图超过大小上限');
      }
      data.add(chunk);
    }
    return data.takeBytes();
  } finally {
    deadline.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}

/// A successful HTTP response might still be HTML or a damaged image. Decode
/// a small first frame before reporting that this illustration is available.
Future<void> verifyChapterIllustration(Uint8List source) async {
  final bytes = Platform.isWindows && looksLikeHeif(source)
      ? await WicHeifDecoder.decodePng(source, maxWidth: 64, maxHeight: 64)
      : source;
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: 32,
    targetHeight: 32,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    frame.image.dispose();
  } finally {
    codec.dispose();
  }
}
