import 'package:flutter/services.dart';

/// Thrown when an illustration cannot be turned into pixels.
///
/// [retryable] is false when a fresh download cannot help — a missing HEIF or
/// HEVC decoder, or a payload the decoder refuses. Keeping the cached bytes
/// then avoids downloading the same illustration again.
class ReaderImageFailure implements Exception {
  const ReaderImageFailure(this.message, {this.retryable = true});

  final String message;
  final bool retryable;

  @override
  String toString() => 'ReaderImageFailure: $message';
}

/// Windows bridge that turns HEVC-coded HEIF stills into PNG through WIC.
///
/// Flutter's Skia codecs have no HEIF support on Windows, so a chapter
/// illustration served as HEIC could be downloaded and cached but never drawn.
/// The runner decodes it and answers with PNG, which the engine's normal image
/// decoder then reads, so no raw-pixel ownership rules cross the boundary.
class WicHeifDecoder {
  static const _channel = MethodChannel('fqapp/heic_images');

  static Future<Uint8List> decodePng(
    Uint8List bytes, {
    int maxWidth = 2048,
    int maxHeight = 4096,
  }) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('decode', {
        'bytes': bytes,
        'maxWidth': maxWidth,
        'maxHeight': maxHeight,
      });
      final png = result?['png'];
      if (png is! Uint8List || png.length < 8) {
        throw const ReaderImageFailure('插图解码结果无效', retryable: false);
      }
      return png;
    } on MissingPluginException {
      throw const ReaderImageFailure(heifUnavailableMessage, retryable: false);
    } on PlatformException catch (error) {
      final keepCachedBytes = switch (error.code) {
        'unsupported_image' ||
        'invalid_arguments' ||
        'invalid_image' ||
        'image_too_large' ||
        'cancelled' ||
        'busy' => true,
        _ => false,
      };
      throw ReaderImageFailure(
        error.code == 'unsupported_image'
            ? heifUnavailableMessage
            : (error.message?.isNotEmpty == true ? error.message! : '插图解码失败'),
        retryable: !keepCachedBytes,
      );
    }
  }
}

/// What to tell the user when this system cannot decode HEIF at all.
const heifUnavailableMessage =
    '系统缺少 HEIF 图像扩展与 HEVC 视频扩展，无法显示该插图；'
    '在 Microsoft Store 安装后重开应用即可';

/// True when [url] names a HEIF still, which is the only case the bridge is
/// used for. The CDN names these `.heic`; query strings carry signatures.
bool isHeifUrl(String url) {
  final Uri? uri = Uri.tryParse(url);
  final String path = (uri != null && uri.path.isNotEmpty)
      ? uri.path
      : url.split('?').first;
  final String lower = path.toLowerCase();
  return lower.endsWith('.heic') || lower.endsWith('.heif');
}

/// True when [data] starts with an ISO base media file header whose brands
/// name HEVC-coded HEIF.
///
/// Deliberately narrow: plain ISO BMFF, MP4 video and AVIF are rejected so they
/// stay on the normal Flutter image path. Only the `ftyp` box is inspected, and
/// the C++ side repeats the check before decoding.
bool looksLikeHeif(Uint8List data) {
  if (data.length < 16) return false;
  // 'ftyp' at offset 4.
  if (data[4] != 0x66 ||
      data[5] != 0x74 ||
      data[6] != 0x79 ||
      data[7] != 0x70) {
    return false;
  }
  final boxSize = (data[0] << 24) | (data[1] << 16) | (data[2] << 8) | data[3];
  // A zero or one box size means "to end of file" / 64-bit size. Neither occurs
  // in the stills the CDN serves, so treat those as malformed instead of
  // scanning the whole payload.
  if (boxSize < 16 || boxSize > data.length) return false;
  final int end = boxSize;

  bool brandAt(int offset, String brand) {
    if (offset + 4 > end || offset + 4 > data.length) return false;
    for (var i = 0; i < 4; i++) {
      if (data[offset + i] != brand.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (brandAt(8, 'avif') || brandAt(8, 'avis')) return false;
  const hevcBrands = [
    'heic',
    'heix',
    'heim',
    'heis',
    'hevc',
    'hevx',
    'hevm',
    'hevs',
  ];
  for (final brand in hevcBrands) {
    if (brandAt(8, brand)) return true;
  }
  const genericBrands = ['mif1', 'mif2', 'msf1'];
  var generic = false;
  for (final brand in genericBrands) {
    if (brandAt(8, brand)) generic = true;
  }
  if (!generic) return false;

  // Compatible brands follow the major brand and the minor version.
  for (var offset = 16; offset + 4 <= end; offset += 4) {
    for (final brand in hevcBrands) {
      if (brandAt(offset, brand)) return true;
    }
  }
  return false;
}
