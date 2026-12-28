/// 本地文本质量检查：找出章节里的逐字重复、包含式重复和相邻句信息重合。
///
/// 全部判定都在本地完成，不请求模型，也不改动正文；结果只用于报告。
/// 语义层面的「同一件事换个说法」仍然判断不了，这里只覆盖能被文本本身
/// 证明的情况。
library;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

/// 一处重复或冗余的类型。
enum AiTextQualityKind {
  /// 同一句话在后面又整句出现了一次。
  duplicateSentence,

  /// 后一句把前一句的内容又说了一遍，只是前面多了几个字。
  repeatedContent,

  /// 同一个括号补充说明出现了多次。
  repeatedParenthetical,

  /// 相邻两句说的几乎是同一件事。
  redundantSentence,
}

/// 一处检测结果。
///
/// 位置都相对段落内的字符偏移，与章节正文一一对应。
@immutable
class AiTextQualityIssue {
  const AiTextQualityIssue({
    required this.kind,
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.text,
    required this.peerParagraphIndex,
    required this.peerStart,
    required this.peerEnd,
    required this.peerText,
    required this.sharedText,
    this.crossChapter = false,
  });

  final AiTextQualityKind kind;

  /// 出问题的段落下标。
  final int paragraphIndex;

  /// 出问题的片段在段落内的起点（含）。
  final int start;

  /// 出问题的片段在段落内的终点（不含）。
  final int end;

  /// 出问题的原文。
  final String text;

  /// 与之重复的那一处所在段落下标。
  final int peerParagraphIndex;

  /// 与之重复的那一处在段落内的起点（含）。
  final int peerStart;

  /// 与之重复的那一处在段落内的终点（不含）。
  final int peerEnd;

  /// 与之重复的那一处的原文。
  final String peerText;

  /// 两处共有的内容，用来在正文里查找。
  final String sharedText;

  /// 重复的那一处是否在上一章。
  ///
  /// 跨章重复多半是作者的口头禅或刻意的复述，所以只报告、不交给模型改写。
  /// 这时 [peerParagraphIndex] 指的是上一章里的段落下标。
  final bool crossChapter;

  /// 用于在正文里查找这段重复内容。
  ///
  /// 信息重复的 [sharedText] 是去标点归一后的片段，正文里往往找不到；
  /// 这类直接返回原文句子。
  String get searchText {
    if (kind == AiTextQualityKind.redundantSentence) return text.trim();
    final shared = sharedText.trim();
    return shared.isEmpty ? text.trim() : shared;
  }
}

/// 一章的检测结果。
@immutable
class AiTextQualityReport {
  const AiTextQualityReport(this.issues);

  const AiTextQualityReport.empty() : issues = const [];

  final List<AiTextQualityIssue> issues;

  bool get isEmpty => issues.isEmpty;

  /// 重复类问题：整句重复、包含式重复、括号重复。
  int get repeatCount => issues
      .where((issue) => issue.kind != AiTextQualityKind.redundantSentence)
      .length;

  /// 冗余类问题：相邻两句信息重合。
  int get redundancyCount => issues
      .where((issue) => issue.kind == AiTextQualityKind.redundantSentence)
      .length;

  /// 报告里出现的段落下标（去重、升序）。
  List<int> get paragraphIndices {
    final indices = issues.map((issue) => issue.paragraphIndex).toSet().toList()
      ..sort();
    return indices;
  }
}

/// 判定重复片段所需的最短长度（按归一化后的字符数算）。
///
/// 太短的句子多半是「好。」「是。」这类对话重复，不算问题。
const int kAiTextQualityMinRepeatLength = 12;

/// 判定相邻句信息重合所需的最短长度。
const int kAiTextQualityMinOverlapLength = 10;

/// 相邻句里有多少内容是上一句已经说过的，达到这个比例就算冗余。
const double kAiTextQualityOverlapRatio = 0.75;

/// 括号补充说明至少要有这么长，才值得当成重复来报。
const int kAiTextQualityMinParentheticalLength = 4;

/// 判定「相邻两句几乎在说同一件事」所需的最短长度。
///
/// 比 [kAiTextQualityMinOverlapLength] 更严：报告用的阈值偏低，用来拦模型的
/// 阈值必须高，否则一句合法的补写也会被当成啰嗦。
const int kAiTextQualityMinRedundantLength = 14;

/// 相邻两句共有的最长连续片段至少这么长，才算啰嗦。
const int kAiTextQualityMinRedundantRun = 12;

/// 共有的连续片段要覆盖后一句的这个比例，才算新造出了啰嗦。
const double kAiTextQualityRedundantRunRatio = 0.85;

/// 正文里的每一句：原文、归一化文本、所属段落与段内偏移。
///
/// 校验器用它比较「改之前」和「改之后」的重复情况，判断模型有没有写出
/// 新的重复句；偏移用于把修改后的句子映射回原文位置。
typedef AiSentenceEntry = ({
  String text,
  String normalized,
  int paragraphIndex,
  int start,
  int end,
});

List<AiSentenceEntry> aiSentences(List<String> paragraphs) {
  final sentences = <AiSentenceEntry>[];
  for (var index = 0; index < paragraphs.length; index++) {
    for (final sentence in _splitSentences(paragraphs[index], index)) {
      sentences.add((
        text: sentence.text,
        normalized: sentence.normalized,
        paragraphIndex: sentence.paragraphIndex,
        start: sentence.start,
        end: sentence.end,
      ));
    }
  }
  return sentences;
}

/// 把检测结果渲染成给模型看的提示词行。
///
/// 只列能被文本本身证明的重复；模型拿到的仍然只是线索，最终还要过校验器。
List<String> aiRepeatHintLines(
  AiTextQualityReport report, {
  int maxItems = 12,
  int maxExcerpt = 40,
}) {
  if (report.isEmpty) return const [];
  final lines = <String>[];
  // 跨章重复不交给模型：作者的口头禅跨章重复是常态，模型改掉反而是误改。
  final reportable = report.issues
      .where((issue) => !issue.crossChapter)
      .toList(growable: false);
  for (final issue in reportable.take(maxItems)) {
    final excerpt = issue.text.trim();
    // 按字素簇截断，避免切断代理对（如 emoji）。
    final chars = excerpt.characters;
    final clipped = chars.length > maxExcerpt
        ? '${chars.take(maxExcerpt)}…'
        : excerpt;
    final peer = issue.peerParagraphIndex == issue.paragraphIndex
        ? '同段前后句'
        : '第${issue.peerParagraphIndex + 1}段';
    lines.add(
      '${lines.length + 1}. 【${_kindLabels[issue.kind]}】'
      '第${issue.paragraphIndex + 1}段「$clipped」与$peer重复。',
    );
  }
  final rest = reportable.length - lines.length;
  if (rest > 0) lines.add('（还有 $rest 处未列出。）');
  return lines;
}

const Map<AiTextQualityKind, String> _kindLabels = {
  AiTextQualityKind.duplicateSentence: '重复句',
  AiTextQualityKind.repeatedContent: '重复表达',
  AiTextQualityKind.repeatedParenthetical: '括号重复',
  AiTextQualityKind.redundantSentence: '信息重复',
};

/// 分析一章正文里的重复与冗余。
///
/// [paragraphs] 与 [AiChapterSnapshot.paragraphs] 一致：按章节顺序给出每段
/// 正文。返回的每条结果都指向具体的段落与偏移，报告层负责展示。
AiTextQualityReport analyzeAiTextQuality(
  List<String> paragraphs, {
  int minRepeatLength = kAiTextQualityMinRepeatLength,
  int minOverlapLength = kAiTextQualityMinOverlapLength,
  double overlapRatio = kAiTextQualityOverlapRatio,
  int minParentheticalLength = kAiTextQualityMinParentheticalLength,
  List<String> previousParagraphs = const [],
}) {
  final sentences = <_Sentence>[];
  for (var index = 0; index < paragraphs.length; index++) {
    sentences.addAll(_splitSentences(paragraphs[index], index));
  }

  final repeats = <AiTextQualityIssue>[
    ..._exactDuplicates(sentences, minRepeatLength),
    ..._containedRepeats(sentences, minRepeatLength),
  ];
  final issues = <AiTextQualityIssue>[
    ...repeats,
    ..._repeatedParentheticals(paragraphs, minParentheticalLength),
    ..._redundantNeighbours(
      sentences,
      minOverlapLength,
      overlapRatio,
      repeats.map((issue) => (issue.paragraphIndex, issue.start)).toSet(),
    ),
    ..._crossChapterRepeats(sentences, previousParagraphs, minRepeatLength),
  ];
  issues.sort((a, b) {
    final byParagraph = a.paragraphIndex.compareTo(b.paragraphIndex);
    return byParagraph != 0 ? byParagraph : a.start.compareTo(b.start);
  });
  return AiTextQualityReport(List.unmodifiable(issues));
}

/// 一句话在章节里整句出现过。
List<AiTextQualityIssue> _exactDuplicates(
  List<_Sentence> sentences,
  int minRepeatLength,
) {
  final issues = <AiTextQualityIssue>[];
  final firstSeen = <String, _Sentence>{};
  for (final sentence in sentences) {
    if (sentence.normalized.length < minRepeatLength) continue;
    final first = firstSeen[sentence.normalized];
    if (first == null) {
      firstSeen[sentence.normalized] = sentence;
      continue;
    }
    // 同一段里的重复更可能是作者有意的排比或对白，不算问题。
    if (first.paragraphIndex == sentence.paragraphIndex) continue;
    issues.add(
      AiTextQualityIssue(
        kind: AiTextQualityKind.duplicateSentence,
        paragraphIndex: sentence.paragraphIndex,
        start: sentence.start,
        end: sentence.end,
        text: sentence.text,
        peerParagraphIndex: first.paragraphIndex,
        peerStart: first.start,
        peerEnd: first.end,
        peerText: first.text,
        sharedText: first.text,
      ),
    );
  }
  return issues;
}

/// 后一句把前一句的内容又说了一遍，只是前面多了几个字。
List<AiTextQualityIssue> _containedRepeats(
  List<_Sentence> sentences,
  int minRepeatLength,
) {
  final issues = <AiTextQualityIssue>[];
  for (var i = 0; i < sentences.length; i++) {
    final later = sentences[i];
    final laterLength = later.normalized.length;
    if (laterLength < minRepeatLength) continue;
    for (var j = 0; j < i; j++) {
      final earlier = sentences[j];
      final earlierLength = earlier.normalized.length;
      if (earlierLength < minRepeatLength) continue;
      // 同段内不算问题；等长的两句要么完全相同（由整句重复负责），
      // 要么互不包含。
      if (later.paragraphIndex == earlier.paragraphIndex) continue;
      if (laterLength == earlierLength) continue;
      final bool contained;
      if (laterLength > earlierLength) {
        contained = later.normalized.contains(earlier.normalized);
      } else {
        contained = earlier.normalized.contains(later.normalized);
      }
      if (!contained) continue;
      issues.add(
        AiTextQualityIssue(
          kind: AiTextQualityKind.repeatedContent,
          paragraphIndex: later.paragraphIndex,
          start: later.start,
          end: later.end,
          text: later.text,
          peerParagraphIndex: earlier.paragraphIndex,
          peerStart: earlier.start,
          peerEnd: earlier.end,
          peerText: earlier.text,
          sharedText: earlierLength <= laterLength ? earlier.text : later.text,
        ),
      );
      break;
    }
  }
  return issues;
}

/// 同一个括号补充说明出现了多次。
List<AiTextQualityIssue> _repeatedParentheticals(
  List<String> paragraphs,
  int minParentheticalLength,
) {
  final issues = <AiTextQualityIssue>[];
  final firstSeen = <String, _Parenthetical>{};
  for (var index = 0; index < paragraphs.length; index++) {
    for (final item in _splitParentheticals(paragraphs[index], index)) {
      if (item.normalized.length < minParentheticalLength) continue;
      final first = firstSeen[item.normalized];
      if (first == null) {
        firstSeen[item.normalized] = item;
        continue;
      }
      // 同一段里的重复更可能是作者有意的排比或对白，不算问题。
      if (first.paragraphIndex == index) continue;
      issues.add(
        AiTextQualityIssue(
          kind: AiTextQualityKind.repeatedParenthetical,
          paragraphIndex: index,
          start: item.start,
          end: item.end,
          text: item.text,
          peerParagraphIndex: first.paragraphIndex,
          peerStart: first.start,
          peerEnd: first.end,
          peerText: first.text,
          sharedText: first.text,
        ),
      );
    }
  }
  return issues;
}

/// 相邻两句说的几乎是同一件事。
List<AiTextQualityIssue> _redundantNeighbours(
  List<_Sentence> sentences,
  int minOverlapLength,
  double overlapRatio,
  Set<(int, int)> alreadyReported,
) {
  final issues = <AiTextQualityIssue>[];
  // 相邻句对里上一句的 bigram 在下一轮会再次用到，缓存上一次算出的结果。
  _Sentence? cachedSentence;
  Set<String>? cachedBigrams;
  Set<String> bigramsOf(_Sentence sentence) {
    if (identical(cachedSentence, sentence)) return cachedBigrams!;
    final grams = _bigrams(sentence.normalized);
    cachedSentence = sentence;
    cachedBigrams = grams;
    return grams;
  }

  for (var i = 1; i < sentences.length; i++) {
    final previous = sentences[i - 1];
    final current = sentences[i];
    if (previous.paragraphIndex != current.paragraphIndex) continue;
    if (current.normalized.length < minOverlapLength) continue;
    // 整句重复已经报过同一句，不再重复报一次。
    if (alreadyReported.contains((current.paragraphIndex, current.start))) {
      continue;
    }
    if (current.normalized == previous.normalized) continue;
    final previousBigrams = bigramsOf(previous);
    final currentBigrams = bigramsOf(current);
    if (currentBigrams.isEmpty) continue;
    var shared = 0;
    for (final gram in currentBigrams) {
      if (previousBigrams.contains(gram)) shared++;
    }
    if (shared / currentBigrams.length < overlapRatio) continue;
    issues.add(
      AiTextQualityIssue(
        kind: AiTextQualityKind.redundantSentence,
        paragraphIndex: current.paragraphIndex,
        start: current.start,
        end: current.end,
        text: current.text,
        peerParagraphIndex: previous.paragraphIndex,
        peerStart: previous.start,
        peerEnd: previous.end,
        peerText: previous.text,
        sharedText: aiLongestCommonRun(previous.normalized, current.normalized),
      ),
    );
  }
  return issues;
}

/// 跨章重复：当前章的某一句在上一章里也出现过。
///
/// 跨章的重复多半是作者的口头禅、复述或世界观的刻意重提，所以只报告，
/// 不写进给模型的提示词段——模型改掉它反而是误改。
List<AiTextQualityIssue> _crossChapterRepeats(
  List<_Sentence> sentences,
  List<String> previousParagraphs,
  int minRepeatLength,
) {
  final issues = <AiTextQualityIssue>[];
  if (previousParagraphs.isEmpty) return issues;
  final previous = <_Sentence>[];
  for (var index = 0; index < previousParagraphs.length; index++) {
    previous.addAll(_splitSentences(previousParagraphs[index], index));
  }
  final exact = <String, _Sentence>{};
  for (final sentence in previous) {
    if (sentence.normalized.length < minRepeatLength) continue;
    exact.putIfAbsent(sentence.normalized, () => sentence);
  }
  final containedPeers = [
    for (final sentence in previous)
      if (sentence.normalized.length >= minRepeatLength) sentence,
  ];
  final reported = <String>{};
  for (final sentence in sentences) {
    if (sentence.normalized.length < minRepeatLength) continue;
    final peer = exact[sentence.normalized];
    if (peer == null) continue;
    reported.add(sentence.normalized);
    issues.add(
      AiTextQualityIssue(
        kind: AiTextQualityKind.duplicateSentence,
        paragraphIndex: sentence.paragraphIndex,
        start: sentence.start,
        end: sentence.end,
        text: sentence.text,
        peerParagraphIndex: peer.paragraphIndex,
        peerStart: peer.start,
        peerEnd: peer.end,
        peerText: peer.text,
        sharedText: sentence.text,
        crossChapter: true,
      ),
    );
  }
  // 包含式重复：后一句把上一章的那句又说了一遍，只是多了几个字。
  for (final sentence in sentences) {
    final sentenceLength = sentence.normalized.length;
    if (sentenceLength < minRepeatLength) continue;
    // 第一层已经按整句报过，不再重复产出包含式条目。
    if (reported.contains(sentence.normalized)) continue;
    for (final peer in containedPeers) {
      final peerLength = peer.normalized.length;
      if (peerLength == sentenceLength) continue;
      final bool contained;
      if (sentenceLength > peerLength) {
        contained = sentence.normalized.contains(peer.normalized);
      } else {
        contained = peer.normalized.contains(sentence.normalized);
      }
      if (!contained) continue;
      issues.add(
        AiTextQualityIssue(
          kind: AiTextQualityKind.repeatedContent,
          paragraphIndex: sentence.paragraphIndex,
          start: sentence.start,
          end: sentence.end,
          text: sentence.text,
          peerParagraphIndex: peer.paragraphIndex,
          peerStart: peer.start,
          peerEnd: peer.end,
          peerText: peer.text,
          sharedText: peerLength <= sentenceLength ? peer.text : sentence.text,
          crossChapter: true,
        ),
      );
      break;
    }
  }
  return issues;
}

/// 一段正文里的句子。
class _Sentence {
  _Sentence({
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.text,
    required this.normalized,
  });

  final int paragraphIndex;
  final int start;
  final int end;
  final String text;
  final String normalized;
}

/// 段落里的一个括号补充说明。
class _Parenthetical {
  _Parenthetical({
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.text,
    required this.normalized,
  });

  final int paragraphIndex;
  final int start;
  final int end;
  final String text;
  final String normalized;
}

/// 句末标点。中文正文里这几种就够切句了。
const Set<int> _sentenceTerminatorUnits = {
  0x3002, // 。
  0xFF01, // ！
  0xFF1F, // ？
  0x21, // !
  0x3F, // ?
  0xFF1B, // ；
  0x3B, // ;
  0x2026, // …
  0x0A, // \n
};

List<_Sentence> _splitSentences(String paragraph, int paragraphIndex) {
  final sentences = <_Sentence>[];
  var start = 0;
  for (var index = 0; index < paragraph.length; index++) {
    if (!_sentenceTerminatorUnits.contains(paragraph.codeUnitAt(index))) {
      continue;
    }
    _addSentence(sentences, paragraph, paragraphIndex, start, index);
    start = index + 1;
  }
  _addSentence(sentences, paragraph, paragraphIndex, start, paragraph.length);
  return sentences;
}

void _addSentence(
  List<_Sentence> sentences,
  String paragraph,
  int paragraphIndex,
  int start,
  int end,
) {
  if (end <= start) return;
  final raw = paragraph.substring(start, end);
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return;
  // text 与 start/end 保持同一口径：区间指向裁剪空白后的正文片段。
  final leading = raw.length - raw.trimLeft().length;
  final trimmedStart = start + leading;
  sentences.add(
    _Sentence(
      paragraphIndex: paragraphIndex,
      start: trimmedStart,
      end: trimmedStart + trimmed.length,
      text: trimmed,
      normalized: normalizeForCompare(trimmed),
    ),
  );
}

/// 括号补充说明的写法：左括号码元到对应右括号的映射。
const Map<int, String> _parentheticalClosers = {
  0xFF08: '）', // （
  0x28: ')', // (
  0x3010: '】', // 【
  0x5B: ']', // [
};

List<_Parenthetical> _splitParentheticals(
  String paragraph,
  int paragraphIndex,
) {
  final items = <_Parenthetical>[];
  var index = 0;
  while (index < paragraph.length) {
    final close = _parentheticalClosers[paragraph.codeUnitAt(index)];
    if (close == null) {
      index++;
      continue;
    }
    final closeIndex = _findMatchingCloser(paragraph, index, close);
    if (closeIndex < 0) {
      index++;
      continue;
    }
    final inner = paragraph.substring(index + 1, closeIndex);
    if (inner.trim().isNotEmpty) {
      items.add(
        _Parenthetical(
          paragraphIndex: paragraphIndex,
          start: index,
          end: closeIndex + 1,
          text: paragraph.substring(index, closeIndex + 1),
          normalized: normalizeForCompare(inner),
        ),
      );
    }
    index = closeIndex + 1;
  }
  return items;
}

/// 从 [openIndex] 开始找与同类型括号匹配的闭括号，支持同类嵌套。
///
/// 不同类型的括号各自独立计数，与标点检查器的启发式口径保持一致；
/// 找不到匹配闭括号时返回 -1，由调用方跳过该左括号继续扫描。
int _findMatchingCloser(String paragraph, int openIndex, String close) {
  final openUnit = paragraph.codeUnitAt(openIndex);
  final closeUnit = close.codeUnitAt(0);
  var depth = 1;
  for (var index = openIndex + 1; index < paragraph.length; index++) {
    final unit = paragraph.codeUnitAt(index);
    if (unit == openUnit) {
      depth++;
    } else if (unit == closeUnit) {
      depth--;
      if (depth == 0) return index;
    }
  }
  return -1;
}

/// 归一化：去掉空白与标点，全角字母数字折成半角。
///
/// 归一化只用于比较，所以标点与空白不参与判定；数字与字母保留，因为
/// 「15级」和「16级」不是同一句话。数字之间的 `.` `,` `:` 也保留，避免
/// 「1.5级」与「15级」、「1,000」与「1000」被当成同一句。
String normalizeForCompare(String text) {
  final folded = [for (final rune in text.runes) _foldFullWidth(rune)];
  final buffer = StringBuffer();
  for (var i = 0; i < folded.length; i++) {
    final rune = folded[i];
    if (_isBlankRune(rune)) continue;
    if (_isDigitSeparator(rune) && _betweenDigits(folded, i)) {
      buffer.writeCharCode(rune);
      continue;
    }
    if (_isPunctuationRune(rune)) continue;
    buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

/// 把归一化后的文本切成相邻两字一组。
Set<String> _bigrams(String normalized) {
  final grams = <String>{};
  if (normalized.length < 2) return grams;
  for (var index = 0; index + 1 < normalized.length; index++) {
    grams.add(normalized.substring(index, index + 2));
  }
  return grams;
}

/// 两段归一化文本共有的最长连续片段（任意位置）。
///
/// 找真正的公共子串，所以「后一句照着前一句写、只差一个字」这种复读能被认出来。
String aiLongestCommonSubstring(String left, String right) {
  if (left.isEmpty || right.isEmpty) return '';
  final a = left.length > 200 ? left.substring(0, 200) : left;
  final b = right.length > 200 ? right.substring(0, 200) : right;
  var best = '';
  // 复用两行 DP 数组并交换，避免每个字符重新分配一整行。
  var previous = List<int>.filled(b.length + 1, 0);
  var current = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      if (a.codeUnitAt(i - 1) != b.codeUnitAt(j - 1)) {
        current[j] = 0;
        continue;
      }
      final value = previous[j - 1] + 1;
      current[j] = value;
      if (value > best.length) best = a.substring(i - value, i);
    }
    final swap = previous;
    previous = current;
    current = swap;
  }
  return best;
}

/// 两段归一化文本共有的最长连续片段。
///
/// 历史上这里只匹配 `right` 开头，现已与 [aiLongestCommonSubstring] 统一，
/// 取任意位置的最长公共子串。
String aiLongestCommonRun(String left, String right) =>
    aiLongestCommonSubstring(left, right);

bool _isBlankRune(int rune) =>
    rune == 0x20 ||
    rune == 0x09 ||
    rune == 0x0A ||
    rune == 0x0D ||
    rune == 0x00A0 ||
    rune == 0x3000 ||
    (rune >= 0x2000 && rune <= 0x200A);

bool _isPunctuationRune(int rune) =>
    (rune >= 0x21 && rune <= 0x2F) ||
    (rune >= 0x3A && rune <= 0x40) ||
    (rune >= 0x5B && rune <= 0x60) ||
    (rune >= 0x7B && rune <= 0x7E) ||
    (rune >= 0x2010 && rune <= 0x2027) ||
    (rune >= 0x2030 && rune <= 0x205E) ||
    (rune >= 0x3001 && rune <= 0x303F) ||
    // 全角标点分四段，中间夹着全角数字与字母，不能一起当标点。
    (rune >= 0xFF01 && rune <= 0xFF0F) ||
    (rune >= 0xFF1A && rune <= 0xFF20) ||
    (rune >= 0xFF3B && rune <= 0xFF40) ||
    (rune >= 0xFF5B && rune <= 0xFF65);

int _foldFullWidth(int rune) {
  if (rune >= 0xFF01 && rune <= 0xFF5E) return rune - 0xFEE0;
  return rune;
}

bool _isDigitSeparator(int rune) =>
    rune == 0x2E || rune == 0x2C || rune == 0x3A;

/// 数字之间的分隔符（如小数点和千分位）保留。
bool _betweenDigits(List<int> folded, int index) {
  if (index <= 0 || index + 1 >= folded.length) return false;
  return _isAsciiDigit(folded[index - 1]) && _isAsciiDigit(folded[index + 1]);
}

bool _isAsciiDigit(int rune) => rune >= 0x30 && rune <= 0x39;
