import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../chapter_text_formatter.dart';
import 'ai_models.dart';

/// 把章节正文解析成段落列表，供跨章比对使用。
///
/// 取段规则与 [AiChapterSnapshotBuilder.fromContent] 完全一致（同一套正文
/// 快照：含图注、保留原始空白与空段，传 [chapterTitle] 时同样剔除标题），
/// 避免跨章重复报告的段号跟正文错位。跨章比对只是报告，解析失败不该影响
/// 阅读，所以这里不抛异常、退回按行切分。
List<String> aiParagraphsFromChapterText(
  String text, {
  String chapterTitle = '',
}) {
  if (text.trim().isEmpty) return const [];
  try {
    final content = ChapterContent.isStructuredCache(text)
        ? ChapterContent.fromCacheText(text)
        : parseChapterContent(text);
    return AiChapterSnapshotBuilder.fromContent(
      content,
      chapterTitle,
    ).paragraphs;
  } catch (_) {
    // 落到下面的按行切分。
  }
  return text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}

/// 上游段评编号（`ChapterParagraph.paraIndex`）到快照段落下标的映射。
///
/// 段评接口的 `paraIndex` 是正文块上的 `<p idx="N">` 编号，而快照会剔除
/// 章节标题、保留图注等，两套下标并不总是一致。未命中引文的读者留言需要
/// 用这个映射把上游段号换算成模型看到的快照段号；映射不到的段落不放进
/// 结果，调用方据此省略段号而不是给出错误段号。
Map<int, int> aiSnapshotParaIndexMap(
  ChapterContent content,
  AiChapterSnapshot snapshot,
) {
  final map = <int, int>{};
  for (var i = 0; i < snapshot.paragraphBlockIndices.length; i++) {
    final blockIndex = snapshot.paragraphBlockIndices[i];
    if (blockIndex < 0 || blockIndex >= content.blocks.length) continue;
    final block = content.blocks[blockIndex];
    if (block is! ChapterParagraph) continue;
    final paraIndex = block.paraIndex;
    if (paraIndex == null) continue;
    map.putIfAbsent(paraIndex, () => i);
  }
  return map;
}

class AiSnapshotException implements Exception {
  const AiSnapshotException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 构建单章的不可变 `canonical_text_v1` 视图。
///
/// 阅读器的正文解析已经把换行、NBSP、首尾空白与空行规整成实际渲染的正文，
/// 所以这里拿到的段落就是章节正文的真实视图。标题与图片不进入哈希；修改
/// 必须落在 [requestText]（各段用 `\n` 连接）的单个段落内。
class AiChapterSnapshotBuilder {
  const AiChapterSnapshotBuilder._();

  static AiChapterSnapshot fromContent(
    ChapterContent content,
    String chapterTitle,
  ) {
    // 保留原始正文块下标：AiApply 按块下标把修改写回正文，剔除标题不能
    // 重新编号其余块。
    final titleKey = chapterTitle.replaceAll(RegExp(r'\s+'), '');
    var titleIndex = -1;
    if (titleKey.isNotEmpty) {
      for (var i = 0; i < content.blocks.length; i++) {
        final block = content.blocks[i];
        if (block is! ChapterParagraph || block.isImageCaption) continue;
        if (block.text.replaceAll(RegExp(r'\s+'), '') == titleKey) {
          titleIndex = i;
        }
        break;
      }
    }

    final paragraphs = <String>[];
    final blockIndices = <int>[];
    for (var i = 0; i < content.blocks.length; i++) {
      if (i == titleIndex) continue;
      final block = content.blocks[i];
      if (block is! ChapterParagraph) continue;
      if (block.text.contains('\n')) {
        throw const AiSnapshotException('章节段落包含换行，无法建立规范正文');
      }
      if (block.text.contains('\uFFFC')) {
        throw const AiSnapshotException('章节正文包含图片占位符，已跳过 AI 校对');
      }
      paragraphs.add(block.text);
      blockIndices.add(i);
    }

    final starts = <int>[];
    var offset = 0;
    for (final paragraph in paragraphs) {
      starts.add(offset);
      offset += paragraph.length + 1;
    }
    final requestText = paragraphs.join('\n');

    final canonicalBytes = _canonicalBytes(paragraphs);
    final canonicalHash = sha256.convert(canonicalBytes).toString();
    final fingerprintBytes = BytesBuilder(copy: false)
      ..add(_u32(paragraphs.length));
    for (final paragraph in paragraphs) {
      fingerprintBytes.add(_u64(utf8.encode(paragraph).length));
    }
    final fingerprint = sha256.convert(fingerprintBytes.takeBytes()).toString();

    return AiChapterSnapshot(
      paragraphs: List.unmodifiable(paragraphs),
      paragraphBlockIndices: List.unmodifiable(blockIndices),
      paragraphStarts: List.unmodifiable(starts),
      requestText: requestText,
      canonicalHash: canonicalHash,
      canonicalVersion: 1,
      sourceUtf16Length: requestText.length,
      paragraphBoundaryFingerprint: fingerprint,
    );
  }

  static Uint8List _canonicalBytes(List<String> paragraphs) {
    final builder = BytesBuilder(copy: false);
    builder.add(utf8.encode('fqapp-ai-paragraphs-v1\u0000'));
    builder.add(_u32(paragraphs.length));
    for (final paragraph in paragraphs) {
      final bytes = utf8.encode(paragraph);
      builder.add(_u64(bytes.length));
      builder.add(bytes);
    }
    return builder.takeBytes();
  }

  static Uint8List _u32(int value) {
    final bytes = ByteData(4)..setUint32(0, value, Endian.big);
    return bytes.buffer.asUint8List();
  }

  static Uint8List _u64(int value) {
    final bytes = ByteData(8)..setUint64(0, value, Endian.big);
    return bytes.buffer.asUint8List();
  }
}
