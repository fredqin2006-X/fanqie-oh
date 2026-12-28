import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

import '../models/legado_book_source.dart';

/// Import/export helpers for Legado JSON book sources across all four channels:
/// file, clipboard text, remote URL, and QR code (encode payload / decode PNG/JPG).
class LegadoSourceIo {
  LegadoSourceIo._();

  /// Maximum QR code byte payload (Version 40 Low EC ~ 2953 bytes).
  static const int maxQrPayloadBytes = 2400;

  /// Decode UTF-8 (or fallback GBK) bytes from a file or HTTP response into
  /// a list of [LegadoBookSource] objects.
  static List<LegadoBookSource> parseBytes(Uint8List bytes) {
    String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      text = gbk.decode(bytes);
    }
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    return LegadoBookSource.parseJsonText(text);
  }

  /// Read and parse a local JSON file containing one or more Legado sources.
  static Future<List<LegadoBookSource>> importFromFile(String path) async {
    final file = File(path);
    final bytes = await file.readAsBytes();
    final parsed = parseBytes(bytes);
    if (parsed.isEmpty) {
      throw const FormatException('文件中未解析到有效的 Legado 书源 JSON');
    }
    return parsed;
  }

  /// Fetch and parse Legado book sources from a remote HTTP/HTTPS URL.
  static Future<List<LegadoBookSource>> importFromUrl(
    String rawUrl, {
    http.Client? client,
  }) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw const FormatException('请输入有效的 http/https 书源订阅链接');
    }
    final ownsClient = client == null;
    final c = client ?? http.Client();
    try {
      final resp = await c
          .get(
            uri,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36',
              'Accept': 'application/json, text/plain, */*',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('拉取书源失败（HTTP ${resp.statusCode}）', uri: uri);
      }
      final parsed = parseBytes(resp.bodyBytes);
      if (parsed.isEmpty) {
        throw const FormatException('链接内容中未找到有效的 Legado 书源 JSON');
      }
      return parsed;
    } finally {
      if (ownsClient) c.close();
    }
  }

  /// Parse clipboard content: supports either raw JSON (single object or array)
  /// or an http/https URL pointing to a community book source JSON.
  static Future<List<LegadoBookSource>> importFromTextOrUrl(
    String rawText, {
    http.Client? client,
  }) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('内容为空');
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return importFromUrl(trimmed, client: client);
    }
    final parsed = LegadoBookSource.parseJsonText(trimmed);
    if (parsed.isEmpty) {
      throw const FormatException('未解析到有效的 Legado 书源 JSON');
    }
    return parsed;
  }

  /// Decode a QR code image (PNG/JPEG/WebP/BMP) using pure-Dart `zxing2` and
  /// parse its payload as either raw Legado JSON or a remote subscription URL.
  static String decodeQrImageBytes(Uint8List imageBytes) {
    final decoded = img.decodeImage(imageBytes);
    if (decoded == null) {
      throw const FormatException('无法解析图片文件');
    }
    final pixels = Int32List(decoded.width * decoded.height);
    var idx = 0;
    for (var y = 0; y < decoded.height; y++) {
      for (var x = 0; x < decoded.width; x++) {
        final p = decoded.getPixel(x, y);
        final a = p.a.toInt() & 0xff;
        final r = p.r.toInt() & 0xff;
        final g = p.g.toInt() & 0xff;
        final b = p.b.toInt() & 0xff;
        pixels[idx++] = (a << 24) | (r << 16) | (g << 8) | b;
      }
    }
    final source = RGBLuminanceSource(decoded.width, decoded.height, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    final reader = QRCodeReader();
    final result = reader.decode(bitmap);
    return result.text;
  }

  /// Import Legado book sources from a local QR code image file.
  static Future<List<LegadoBookSource>> importFromQrImageFile(
    String imagePath, {
    http.Client? client,
  }) async {
    final bytes = await File(imagePath).readAsBytes();
    final payload = decodeQrImageBytes(bytes);
    return importFromTextOrUrl(payload, client: client);
  }

  /// Format book sources as pretty-printed standard Legado JSON array.
  static String exportToJsonString(
    List<LegadoBookSource> sources, {
    bool pretty = true,
  }) {
    final list = sources.map((s) => s.toJson()).toList(growable: false);
    if (pretty) {
      return const JsonEncoder.withIndent('  ').convert(list);
    }
    return jsonEncode(list);
  }

  /// Build a compact QR-safe string for a single [LegadoBookSource]. Throws
  /// [ArgumentError] if the serialized JSON exceeds QR Version 40 capacity.
  static String buildQrPayload(LegadoBookSource source) {
    final compact = jsonEncode(source.toJson());
    if (utf8.encode(compact).length > maxQrPayloadBytes) {
      throw ArgumentError(
        '该书源 JSON 体积（${utf8.encode(compact).length} B）超出二维码单码容量上限，请改用文件或剪贴板导出。',
      );
    }
    return compact;
  }

  /// Export book sources to a local file path.
  static Future<File> exportToFile(
    List<LegadoBookSource> sources,
    String outputPath,
  ) async {
    final file = File(outputPath);
    await file.parent.create(recursive: true);
    return file.writeAsString(exportToJsonString(sources), flush: true);
  }
}
