import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Parsed structural summary of a local PDF file (pure Dart, zero DRM bypass).
@immutable
class LocalPdfMetadata {
  const LocalPdfMetadata({
    required this.version,
    required this.pageCount,
    this.title,
  });

  final String version;
  final int pageCount;
  final String? title;
}

@immutable
class RenderedPdfPage {
  const RenderedPdfPage({
    required this.bytes,
    this.rgbaStride,
    required this.width,
    required this.height,
    required this.pageCount,
  });

  final Uint8List bytes;

  /// Bytes per row of RGBA8888, or null for legacy encoded images.
  final int? rgbaStride;
  final int width;
  final int height;
  final int pageCount;
}

class LocalPdfException implements Exception {
  const LocalPdfException(this.code, this.message);

  final String code;
  final String message;

  bool get isEncrypted => code == 'PDF_ENCRYPTED';
  bool get isUnsupportedPlatform => code == 'PDF_UNSUPPORTED_PLATFORM';

  @override
  String toString() => message;
}

/// Validates PDF header/flavor, detects encryption dictionaries, and estimates
/// physical page count without modifying or decrypting the document.
LocalPdfMetadata inspectPdfBytes(Uint8List bytes) {
  if (bytes.length < 8) {
    throw const FormatException('PDF 文件内容为空或已截断');
  }
  final headerWindow = latin1.decode(
    bytes.sublist(0, bytes.length < 1024 ? bytes.length : 1024),
    allowInvalid: true,
  );
  final headerMatch = RegExp(r'%PDF-(\d+\.\d+)').firstMatch(headerWindow);
  if (headerMatch == null) {
    throw const FormatException('无效的 PDF 文件：缺少 %PDF 文件头');
  }
  final version = headerMatch.group(1)!;
  final ascii = latin1.decode(bytes, allowInvalid: true);
  if (!ascii.contains('%%EOF') && !ascii.contains('endobj')) {
    throw const FormatException('PDF 文件结构不完整，无法读取');
  }
  // Reject encrypted/DRM-protected PDFs honestly rather than attempting bypass.
  if (RegExp(r'/Encrypt(?:\s+\d+\s+\d+\s+R|\s*<<)').hasMatch(ascii)) {
    throw const FormatException('此 PDF 已加密或受密码保护，暂不支持导入');
  }

  // Prefer `/Type /Pages` `/Count N` if present, otherwise count `/Type /Page`
  // objects (excluding `/Type /Pages`).
  var pages = 0;
  for (final match in RegExp(
    r'/Type\s*/Pages\b[^]*?/Count\s+(\d+)',
  ).allMatches(ascii)) {
    final candidate = int.tryParse(match.group(1) ?? '') ?? 0;
    if (candidate > pages) pages = candidate;
  }
  if (pages <= 0) {
    pages = RegExp(r'/Type\s*/Page(?![a-zA-Z])').allMatches(ascii).length;
  }
  if (pages <= 0) {
    throw const FormatException('未在 PDF 中识别到可阅读页面');
  }

  String? title;
  final titleMatch = RegExp(r'/Title\s*\(([^()\\]{1,200})\)').firstMatch(ascii);
  if (titleMatch != null) {
    final candidate = titleMatch.group(1)?.trim();
    if (candidate != null && candidate.isNotEmpty) {
      title = candidate;
    }
  }

  return LocalPdfMetadata(
    version: version,
    pageCount: pages.clamp(1, 20000),
    title: title,
  );
}

abstract class LocalPdfRenderer {
  Future<int> pageCount(String path);

  Future<RenderedPdfPage> renderPage(
    String path, {
    required int pageIndex,
    required int targetWidth,
  });
}

class MethodChannelLocalPdfRenderer implements LocalPdfRenderer {
  const MethodChannelLocalPdfRenderer({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'fqapp/pdf_renderer',
  );

  final MethodChannel _channel;

  Future<void> close(String path) async {
    try {
      await _channel.invokeMethod<void>('closePdf', {'path': path});
    } on MissingPluginException {
      // Unsupported platform or legacy renderer.
    } on PlatformException {
      // Best effort on route disposal.
    }
  }

  @override
  Future<int> pageCount(String path) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'inspectPdf',
        {'path': path},
      );
      final count = raw?['pageCount'];
      if (count is int && count > 0) return count;
      throw const LocalPdfException('PDF_INVALID', '无法读取 PDF 页数');
    } on MissingPluginException {
      throw const LocalPdfException(
        'PDF_UNSUPPORTED_PLATFORM',
        '当前平台暂不支持原生 PDF 渲染，请在 Android 设备上阅读本地 PDF',
      );
    } on PlatformException catch (error) {
      throw LocalPdfException(
        error.code,
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'PDF 打开失败',
      );
    }
  }

  @override
  Future<RenderedPdfPage> renderPage(
    String path, {
    required int pageIndex,
    required int targetWidth,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'renderPage',
        {'path': path, 'pageIndex': pageIndex, 'targetWidth': targetWidth},
      );
      final bytes = raw?['bytes'];
      final width = raw?['width'];
      final height = raw?['height'];
      final count = raw?['pageCount'];
      if (bytes is Uint8List && width is int && height is int && count is int) {
        final stride = raw?['rgbaStride'];
        if (stride != null &&
            (stride is! int ||
                width <= 0 ||
                height <= 0 ||
                stride < width * 4 ||
                bytes.length < stride * height)) {
          throw const LocalPdfException('PDF_INVALID', 'PDF 像素数据不完整');
        }
        return RenderedPdfPage(
          bytes: bytes,
          rgbaStride: stride as int?,
          width: width,
          height: height,
          pageCount: count,
        );
      }
      throw const LocalPdfException('PDF_INVALID', 'PDF 页面渲染结果无效');
    } on MissingPluginException {
      throw const LocalPdfException(
        'PDF_UNSUPPORTED_PLATFORM',
        '当前平台暂不支持原生 PDF 渲染，请在 Android 设备上阅读本地 PDF',
      );
    } on PlatformException catch (error) {
      throw LocalPdfException(
        error.code,
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'PDF 页面渲染失败',
      );
    }
  }
}
