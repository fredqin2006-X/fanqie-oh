import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// Encodings offered by TXT export and by the explicit import fallback.
///
/// GBK is the codec supplied by `charset`; it does not claim the additional
/// mappings in the full GB18030 standard. Every non-UTF encoding is validated
/// by round-tripping before bytes are written, so an unrepresentable rune is
/// reported instead of being replaced silently.
enum TxtEncoding { utf8, utf8Bom, utf16Le, utf16Be, gbk }

extension TxtEncodingLabel on TxtEncoding {
  String get label => switch (this) {
    TxtEncoding.utf8 => 'UTF-8',
    TxtEncoding.utf8Bom => 'UTF-8（含 BOM）',
    TxtEncoding.utf16Le => 'UTF-16 LE（含 BOM）',
    TxtEncoding.utf16Be => 'UTF-16 BE（含 BOM）',
    TxtEncoding.gbk => 'GBK（CP936）',
  };
}

/// Raised when bytes are neither BOM-marked UTF nor valid UTF-8. Legacy
/// code-page encodings cannot be identified reliably from bytes alone, so the
/// import UI asks the user to select one explicitly.
class TxtEncodingSelectionRequired extends FormatException {
  const TxtEncodingSelectionRequired()
    : super('无法可靠识别 TXT 编码，请选择 UTF-8、UTF-16 LE、UTF-16 BE 或 GBK');
}

/// Encodes text without allowing code-page replacement characters to pass.
Uint8List encodeTxtText(String text, TxtEncoding encoding) {
  final List<int> bytes = switch (encoding) {
    TxtEncoding.utf8 => utf8.encode(text),
    TxtEncoding.utf8Bom => [0xef, 0xbb, 0xbf, ...utf8.encode(text)],
    TxtEncoding.utf16Le => _encodeUtf16(text, littleEndian: true),
    TxtEncoding.utf16Be => _encodeUtf16(text, littleEndian: false),
    TxtEncoding.gbk => gbk.encode(text),
  };
  final String decoded;
  try {
    decoded = decodeTxtBytes(Uint8List.fromList(bytes), encoding: encoding);
  } on FormatException catch (error) {
    throw FormatException(
      '所选 ${encoding.label} 无法完整表示正文，未写入文件；请改用 UTF-8 或 UTF-16。'
      '（${error.message}）',
    );
  }
  if (decoded != text) {
    throw FormatException(
      '所选 ${encoding.label} 无法完整表示正文，未写入文件；请改用 UTF-8 或 UTF-16。',
    );
  }
  return Uint8List.fromList(bytes);
}

/// Decodes TXT using explicit BOMs or strict UTF-8 detection. Ambiguous
/// non-UTF-8 bytes require [encoding] from a user-visible choice.
String decodeTxtBytes(Uint8List bytes, {TxtEncoding? encoding}) {
  final detected = encoding ?? _detectTxtEncoding(bytes);
  final body = _withoutMatchingBom(bytes, detected);
  final decoded = switch (detected) {
    TxtEncoding.utf8 || TxtEncoding.utf8Bom => utf8.decode(body),
    TxtEncoding.utf16Le => _decodeUtf16(body, littleEndian: true),
    TxtEncoding.utf16Be => _decodeUtf16(body, littleEndian: false),
    TxtEncoding.gbk => gbk.decode(body),
  };
  if (detected == TxtEncoding.gbk && !_sameBytes(gbk.encode(decoded), body)) {
    throw FormatException('所选 ${detected.label} 含无效或不支持的字节');
  }
  return decoded.replaceFirst(RegExp('^\\uFEFF'), '');
}

TxtEncoding _detectTxtEncoding(Uint8List bytes) {
  if (bytes.length >= 4 &&
      ((bytes[0] == 0xff &&
              bytes[1] == 0xfe &&
              bytes[2] == 0x00 &&
              bytes[3] == 0x00) ||
          (bytes[0] == 0x00 &&
              bytes[1] == 0x00 &&
              bytes[2] == 0xfe &&
              bytes[3] == 0xff))) {
    throw const FormatException('暂不支持 UTF-32 TXT，请另存为 UTF-8 或 UTF-16');
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return TxtEncoding.utf8Bom;
  }
  if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
    return TxtEncoding.utf16Le;
  }
  if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
    return TxtEncoding.utf16Be;
  }
  try {
    utf8.decode(bytes);
    return TxtEncoding.utf8;
  } on FormatException {
    throw const TxtEncodingSelectionRequired();
  }
}

Uint8List _withoutMatchingBom(Uint8List bytes, TxtEncoding encoding) {
  final skip = switch (encoding) {
    TxtEncoding.utf8Bom =>
      bytes.length >= 3 &&
              bytes[0] == 0xef &&
              bytes[1] == 0xbb &&
              bytes[2] == 0xbf
          ? 3
          : 0,
    TxtEncoding.utf16Le =>
      bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe ? 2 : 0,
    TxtEncoding.utf16Be =>
      bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff ? 2 : 0,
    _ => 0,
  };
  return skip == 0 ? bytes : Uint8List.sublistView(bytes, skip);
}

List<int> _encodeUtf16(String text, {required bool littleEndian}) {
  final bytes = <int>[
    if (littleEndian) 0xff else 0xfe,
    if (littleEndian) 0xfe else 0xff,
  ];
  for (final unit in text.codeUnits) {
    bytes.addAll(
      littleEndian ? [unit & 0xff, unit >> 8] : [unit >> 8, unit & 0xff],
    );
  }
  return bytes;
}

String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  if (bytes.length.isOdd) throw const FormatException('UTF-16 字节长度不完整');
  final units = [
    for (var i = 0; i < bytes.length; i += 2)
      littleEndian
          ? bytes[i] | bytes[i + 1] << 8
          : bytes[i] << 8 | bytes[i + 1],
  ];
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (i + 1 >= units.length ||
          units[i + 1] < 0xdc00 ||
          units[i + 1] > 0xdfff) {
        throw const FormatException('UTF-16 含无效代理项');
      }
      i++;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      throw const FormatException('UTF-16 含无效代理项');
    }
  }
  return String.fromCharCodes(units);
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Normalizes imported TXT without changing its retained original byte file.
/// The reader cache and chapter IDs are produced from this normalized copy.
String sanitizeTxtForImport(String text) => text
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\f', '\n\n')
    .replaceAll('\uFEFF', '')
    .replaceAll('\u0000', '')
    .replaceAllMapped(_invalidControls, (_) => '\u200B')
    .trim();

/// Returns a display-safe copy while keeping one UTF-16 code unit for every
/// removed control or BOM. This keeps selection and source-anchor offsets
/// stable; zero-width spaces are removed at paragraph edges by the reader.
String sanitizeTxtForDisplay(String text) =>
    text.replaceAllMapped(_displayControls, (_) => '\u200B');

final _invalidControls = RegExp(r'[\x00-\x08\x0B\x0E-\x1F\x7F-\x84\x86-\x9F]');
final _displayControls = RegExp(
  r'[\uFEFF\x00-\x08\x0B\x0E-\x1F\x7F-\x84\x86-\x9F]',
);
