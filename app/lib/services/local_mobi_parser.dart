import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'txt_toc_splitter.dart';

/// Parsed output of a local MOBI / PalmDOC book.
@immutable
class ParsedLocalMobi {
  const ParsedLocalMobi({
    required this.title,
    required this.author,
    required this.chapters,
    this.coverBytes,
    this.coverExtension,
  });

  final String title;
  final String author;
  final List<({String title, String text, String volumeName})> chapters;
  final Uint8List? coverBytes;
  final String? coverExtension;
}

const int _maxMobiTextBytes = 48 * 1024 * 1024;
const int _maxMobiChapters = 20000;

/// Parses an unencrypted PalmDOC / MOBI6 binary into chapters and metadata.
///
/// Encrypted / DRM-protected MOBI files are rejected explicitly without any
/// bypass or decryption attempt.
ParsedLocalMobi parseLocalMobiBytes({
  required String fallbackTitle,
  required Uint8List bytes,
}) {
  if (bytes.length < 78) {
    throw const FormatException('无效的 MOBI 文件：文件头长度不足');
  }
  final data = ByteData.sublistView(bytes);
  final type = latin1.decode(bytes.sublist(60, 64), allowInvalid: true);
  final creator = latin1.decode(bytes.sublist(64, 68), allowInvalid: true);
  final isBookMobi = type == 'BOOK' && creator == 'MOBI';
  final isPalmDoc = type == 'TEXt' && creator == 'REAd';
  if (!isBookMobi && !isPalmDoc) {
    throw const FormatException('无效的 MOBI 文件：不是有效的 PalmDB MOBI/PalmDOC 容器');
  }

  final numRecords = data.getUint16(76, Endian.big);
  if (numRecords < 2 || 78 + numRecords * 8 > bytes.length) {
    throw const FormatException('无效的 MOBI 文件：记录表损坏');
  }

  final offsets = <int>[];
  for (var i = 0; i < numRecords; i++) {
    final offset = data.getUint32(78 + i * 8, Endian.big);
    if (offset > bytes.length ||
        (offsets.isNotEmpty && offset < offsets.last)) {
      throw const FormatException('无效的 MOBI 文件：记录偏移无效');
    }
    offsets.add(offset);
  }

  Uint8List recordAt(int index) {
    final start = offsets[index];
    final end = index + 1 < offsets.length ? offsets[index + 1] : bytes.length;
    if (start > end || end > bytes.length) {
      throw const FormatException('无效的 MOBI 文件：记录范围越界');
    }
    return Uint8List.sublistView(bytes, start, end);
  }

  final rec0 = recordAt(0);
  if (rec0.length < 16) {
    throw const FormatException('无效的 MOBI 文件：PalmDOC 头不完整');
  }
  final r0 = ByteData.sublistView(rec0);
  final compression = r0.getUint16(0, Endian.big);
  final textLength = r0.getUint32(4, Endian.big);
  final textRecordCount = r0.getUint16(8, Endian.big);
  final encryptionType = r0.getUint16(12, Endian.big);

  if (encryptionType != 0) {
    throw const FormatException('此 MOBI 文件受 DRM 加密保护，暂不支持导入（不提供解密或绕过）');
  }
  if (compression != 1 && compression != 2) {
    if (compression == 17480) {
      throw const FormatException('暂不支持 HuffCDIC 压缩格式的 MOBI 文件');
    }
    throw FormatException('不支持的 MOBI 压缩算法（代码 $compression）');
  }
  if (textLength > _maxMobiTextBytes) {
    throw const FormatException('MOBI 解压正文超过 48 MB 安全上限');
  }
  if (textRecordCount <= 0 || 1 + textRecordCount > numRecords) {
    throw const FormatException('无效的 MOBI 文件：正文记录数越界');
  }

  // Parse optional MOBI header + EXTH metadata from Record 0.
  var encodingCode = 65001; // UTF-8 default
  var title = _readPdbName(bytes) ?? fallbackTitle;
  var author = '';
  var extraFlags = 0;
  var firstImageIndex = -1;
  int? coverOffset;

  if (rec0.length >= 24 &&
      latin1.decode(rec0.sublist(16, 20), allowInvalid: true) == 'MOBI') {
    final headerLen = r0.getUint32(20, Endian.big);
    if (rec0.length >= 32) {
      encodingCode = r0.getUint32(28, Endian.big);
    }
    if (rec0.length >= 92) {
      final fullNameOffset = r0.getUint32(84, Endian.big);
      final fullNameLength = r0.getUint32(88, Endian.big);
      if (fullNameLength > 0 &&
          fullNameOffset + fullNameLength <= rec0.length) {
        final decodedName = _decodeMobiString(
          rec0.sublist(fullNameOffset, fullNameOffset + fullNameLength),
          encodingCode,
        ).trim();
        if (decodedName.isNotEmpty) title = decodedName;
      }
    }
    if (rec0.length >= 112) {
      final idx = r0.getUint32(108, Endian.big);
      if (idx > 0 && idx < numRecords) firstImageIndex = idx;
    }
    if (headerLen >= 228 && rec0.length >= 244) {
      extraFlags = r0.getUint32(240, Endian.big);
    }
    if (rec0.length >= 132) {
      final exthFlags = r0.getUint32(128, Endian.big);
      final exthStart = 16 + headerLen;
      if ((exthFlags & 0x40) != 0 && exthStart + 12 <= rec0.length) {
        final exth = _parseExth(rec0, exthStart, encodingCode);
        if (exth.title != null && exth.title!.isNotEmpty) {
          title = exth.title!;
        }
        if (exth.author != null && exth.author!.isNotEmpty) {
          author = exth.author!;
        }
        coverOffset = exth.coverOffset;
      }
    }
  }

  // Decompress text records (1 .. textRecordCount).
  final textOut = BytesBuilder(copy: false);
  for (var i = 1; i <= textRecordCount; i++) {
    var rec = recordAt(i);
    if (extraFlags != 0) {
      rec = _stripTrailingData(rec, extraFlags);
    }
    final chunk = compression == 2 ? _decompressPalmDoc(rec) : rec;
    if (textOut.length + chunk.length > _maxMobiTextBytes) {
      throw const FormatException('MOBI 解压正文超过 48 MB 安全上限');
    }
    textOut.add(chunk);
  }

  var rawTextBytes = textOut.takeBytes();
  if (textLength > 0 && rawTextBytes.length > textLength) {
    rawTextBytes = Uint8List.sublistView(rawTextBytes, 0, textLength);
  }
  final decodedBody = _decodeMobiString(rawTextBytes, encodingCode);
  if (decodedBody.trim().isEmpty) {
    throw const FormatException('MOBI 文件未包含可读正文');
  }

  final chapters = _extractChapters(decodedBody, title);

  Uint8List? coverBytes;
  String? coverExtension;
  if (firstImageIndex > 0) {
    final targetIndex = firstImageIndex + (coverOffset ?? 0);
    if (targetIndex >= firstImageIndex && targetIndex < numRecords) {
      final candidate = recordAt(targetIndex);
      final ext = _sniffImageExtension(candidate);
      if (ext != null) {
        coverBytes = Uint8List.fromList(candidate);
        coverExtension = ext;
      }
    }
  }

  return ParsedLocalMobi(
    title: title.trim().isEmpty ? fallbackTitle : title.trim(),
    author: author.trim(),
    chapters: chapters,
    coverBytes: coverBytes,
    coverExtension: coverExtension,
  );
}

String? _readPdbName(Uint8List bytes) {
  final raw = bytes.sublist(0, 32);
  final zero = raw.indexOf(0);
  final slice = zero >= 0 ? raw.sublist(0, zero) : raw;
  final text = utf8.decode(slice, allowMalformed: true).trim();
  return text.isEmpty ? null : text;
}

String _decodeMobiString(Uint8List bytes, int encodingCode) {
  if (encodingCode == 65001) {
    return utf8.decode(bytes, allowMalformed: true);
  }
  if (encodingCode == 1252) {
    return latin1.decode(bytes, allowInvalid: true);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return gbk.decode(bytes, allowMalformed: true);
  }
}

({String? title, String? author, int? coverOffset}) _parseExth(
  Uint8List rec0,
  int start,
  int encodingCode,
) {
  if (latin1.decode(rec0.sublist(start, start + 4), allowInvalid: true) !=
      'EXTH') {
    return (title: null, author: null, coverOffset: null);
  }
  final bd = ByteData.sublistView(rec0);
  final totalLen = bd.getUint32(start + 4, Endian.big);
  final count = bd.getUint32(start + 8, Endian.big);
  final endLimit = (start + totalLen).clamp(start + 12, rec0.length);
  var cursor = start + 12;
  String? title;
  String? author;
  int? coverOffset;
  for (var i = 0; i < count && cursor + 8 <= endLimit; i++) {
    final recType = bd.getUint32(cursor, Endian.big);
    final recLen = bd.getUint32(cursor + 4, Endian.big);
    if (recLen < 8 || cursor + recLen > endLimit) break;
    final payload = rec0.sublist(cursor + 8, cursor + recLen);
    if (recType == 100 && author == null) {
      author = _decodeMobiString(payload, encodingCode).trim();
    } else if (recType == 503) {
      title = _decodeMobiString(payload, encodingCode).trim();
    } else if (recType == 201 && payload.length == 4) {
      coverOffset = ByteData.sublistView(payload).getUint32(0, Endian.big);
    }
    cursor += recLen;
  }
  return (title: title, author: author, coverOffset: coverOffset);
}

Uint8List _stripTrailingData(Uint8List record, int flags) {
  var end = record.length;
  // Bits 1..15 indicate variable-length trailing entries encoded backwards.
  for (var bit = 1; bit < 16; bit++) {
    if ((flags & (1 << bit)) == 0) continue;
    final size = _readTrailingVarInt(record, end);
    if (size <= 0 || size > end) return record;
    end -= size;
  }
  // Bit 0 indicates multibyte overlap trailing data: low 2 bits + 1 bytes.
  if ((flags & 1) != 0 && end > 0) {
    final overlap = (record[end - 1] & 0x03) + 1;
    if (overlap <= end) end -= overlap;
  }
  return Uint8List.sublistView(record, 0, end);
}

int _readTrailingVarInt(Uint8List data, int end) {
  var value = 0;
  var shift = 0;
  for (var i = end - 1; i >= 0 && shift < 28; i--) {
    final byte = data[i];
    value |= (byte & 0x7f) << shift;
    shift += 7;
    if ((byte & 0x80) != 0) break;
  }
  return value;
}

/// Standard PalmDOC LZ77 decompression (compression == 2).
Uint8List _decompressPalmDoc(Uint8List input) {
  final out = <int>[];
  var i = 0;
  while (i < input.length) {
    final b = input[i++];
    if (b == 0x00 || (b >= 0x09 && b <= 0x7f)) {
      out.add(b);
    } else if (b >= 0x01 && b <= 0x08) {
      for (var k = 0; k < b && i < input.length; k++) {
        out.add(input[i++]);
      }
    } else if (b >= 0x80 && b <= 0xbf) {
      if (i >= input.length) break;
      final next = input[i++];
      final pair = (b << 8) | next;
      final distance = (pair & 0x3fff) >> 3;
      final length = (pair & 0x07) + 3;
      if (distance <= 0 || distance > out.length) continue;
      for (var k = 0; k < length; k++) {
        out.add(out[out.length - distance]);
      }
    } else {
      // 0xC0..0xFF: space followed by (byte ^ 0x80)
      out.add(0x20);
      out.add(b ^ 0x80);
    }
  }
  return Uint8List.fromList(out);
}

List<({String title, String text, String volumeName})> _extractChapters(
  String rawHtml,
  String bookTitle,
) {
  final pageBreakPattern = RegExp(
    r'<mbp:pagebreak\b[^>]*/?>',
    caseSensitive: false,
  );
  final sections = rawHtml
      .split(pageBreakPattern)
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  if (sections.length > 1) {
    final chapters = <({String title, String text, String volumeName})>[];
    for (
      var i = 0;
      i < sections.length && chapters.length < _maxMobiChapters;
      i++
    ) {
      final parsed = _htmlSectionToChapter(sections[i], index: i);
      if (parsed != null) chapters.add(parsed);
    }
    if (chapters.isNotEmpty) return chapters;
  }

  final plain = _htmlToPlainText(rawHtml);
  final split = splitTxtChaptersSync(plain, maxChapters: _maxMobiChapters);
  if (split.chapters.isNotEmpty) {
    return [
      for (final ch in split.chapters)
        (title: ch.title, text: ch.text, volumeName: ch.volumeName),
    ];
  }
  return [(title: bookTitle, text: plain.trim(), volumeName: '')];
}

({String title, String text, String volumeName})? _htmlSectionToChapter(
  String htmlFragment, {
  required int index,
}) {
  final doc = html_parser.parseFragment(htmlFragment);
  String? heading;
  for (final tag in const ['h1', 'h2', 'h3', 'h4']) {
    final el = doc.querySelector(tag);
    if (el != null && el.text.trim().isNotEmpty) {
      heading = el.text.trim();
      el.remove();
      break;
    }
  }
  final text = _nodeToParagraphs(doc).trim();
  if (text.isEmpty && (heading == null || heading.isEmpty)) return null;
  final lines = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  final resolvedTitle =
      heading ??
      (lines.isNotEmpty && lines.first.length <= 40
          ? lines.first
          : '第 ${index + 1} 章');
  final resolvedBody =
      heading == null && lines.length > 1 && lines.first == resolvedTitle
      ? lines.sublist(1).join('\n')
      : (text.isEmpty ? resolvedTitle : text);
  return (title: resolvedTitle, text: resolvedBody, volumeName: '');
}

String _htmlToPlainText(String html) {
  final doc = html_parser.parse(html);
  return _nodeToParagraphs(doc.body ?? doc);
}

String _nodeToParagraphs(dom.Node root) {
  final buffer = StringBuffer();
  void walk(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.text.replaceAll(RegExp(r'\s+'), ' '));
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase();
      if (tag == 'script' || tag == 'style' || tag == 'head') return;
      if (tag == 'br') {
        buffer.writeln();
        return;
      }
      final isBlock = const {
        'p',
        'div',
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'li',
        'blockquote',
        'tr',
      }.contains(tag);
      if (isBlock) buffer.writeln();
      for (final child in node.nodes) {
        walk(child);
      }
      if (isBlock) buffer.writeln();
      return;
    }
    for (final child in node.nodes) {
      walk(child);
    }
  }

  walk(root);
  return buffer
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}

String? _sniffImageExtension(Uint8List bytes) {
  if (bytes.length < 8) return null;
  if (bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return 'png';
  }
  if (bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) {
    return 'jpg';
  }
  if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
    return 'gif';
  }
  return null;
}
