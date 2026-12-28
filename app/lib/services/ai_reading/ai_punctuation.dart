/// 本地标点与符号检查：半角标点混用、重复标点、引号括号不配对、汉字或中文标点之间的半角空格。
///
/// 全部判定都在本地完成，不请求模型，也不改动正文；结果既用于面板报告，
/// 也用于给模型的那一段「【标点检查】」线索。
library;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

/// 一处标点或符号问题。
enum AiPunctuationKind {
  /// 中文里用了半角标点。
  halfWidthPunctuation,

  /// 同一个标点连着出现。
  repeatedPunctuation,

  /// 引号或括号没有配对。
  unbalancedPair,

  /// 汉字或中文标点之间有半角空格。
  halfWidthSpace,
}

/// 一处检测结果。
///
/// 位置都相对段落内的字符偏移，与章节正文一一对应。
@immutable
class AiPunctuationIssue {
  const AiPunctuationIssue({
    required this.kind,
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.text,
    required this.detail,
    required this.context,
  });

  final AiPunctuationKind kind;

  /// 出问题的段落下标。
  final int paragraphIndex;

  /// 出问题的片段在段落内的起点（含）。
  final int start;

  /// 出问题的片段在段落内的终点（不含）。
  final int end;

  /// 出问题的那一小段原文。
  final String text;

  /// 给人看的说明。
  final String detail;

  /// 附近的一小段正文。
  final String context;

  /// 用于在正文里查找这段内容。
  ///
  /// 半角空格本身没有可查找的字符，退回到附近的正文。
  String get searchText {
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return context.trim();
  }
}

/// 一章的标点检测结果。
@immutable
class AiPunctuationReport {
  const AiPunctuationReport(this.issues);

  const AiPunctuationReport.empty() : issues = const [];

  final List<AiPunctuationIssue> issues;

  bool get isEmpty => issues.isEmpty;
}

/// 中文里成对使用的括号与引号。
///
/// 每一项是「左, 右」。校验器用同一份清单判断修改有没有把配对拆散。
const List<List<String>> kAiPunctuationPairs = [
  ['“', '”'],
  ['‘', '’'],
  ['「', '」'],
  ['『', '』'],
  ['（', '）'],
  ['【', '】'],
  ['《', '》'],
  ['〈', '〉'],
  ['〔', '〕'],
  ['(', ')'],
  ['[', ']'],
];

/// 跨段对白只对引号成立：上一段以开头引号收尾、下一段再以同一个
/// 开头引号起头。括号类不能跨段续接，否则连续两段以「（」开头会被
/// 误判为合法对白而漏报。
const List<List<String>> kAiDialoguePairs = [
  ['“', '”'],
  ['‘', '’'],
  ['「', '」'],
  ['『', '』'],
];

/// 全角标点。
const String kAiCjkPunctuation =
    '、。，．；：？！（）【】《》'
    '〈〉「」『』〔〕…—·～'
    '“”‘’';

/// 半角标点里真正算「混用」的那些。
///
/// 括号不在这里：不配对的半角括号由配对检查单独报出来，平衡的半角括号
/// 只是写法偏好，不当成错误。
const String kAiHalfWidthPunctuation = ',.;:!?"';

/// 允许连着出现的标点。
///
/// 省略号和破折号本来就是两个一组，重复出现是正常的。
const String kAiRepeatAllowedPunctuation = '…—―';

final Set<int> _cjkPunctuationUnits = kAiCjkPunctuation.codeUnits.toSet();
final Set<int> _halfWidthPunctuationUnits = kAiHalfWidthPunctuation.codeUnits
    .toSet();
final Set<int> _repeatAllowedUnits = kAiRepeatAllowedPunctuation.codeUnits
    .toSet();
final Set<int> _dialogueOpenUnits = {
  for (final pair in kAiDialoguePairs) pair[0].codeUnitAt(0),
};

/// 成对符号码元到角色的映射：正数是左半边，负数是右半边，绝对值减一是
/// 对子下标。
final Map<int, int> _pairRoles = () {
  final roles = <int, int>{};
  for (var i = 0; i < kAiPunctuationPairs.length; i++) {
    roles[kAiPunctuationPairs[i][0].codeUnitAt(0)] = i + 1;
    roles[kAiPunctuationPairs[i][1].codeUnitAt(0)] = -(i + 1);
  }
  return roles;
}();

/// 一段文字里没有被配上的引号与括号。
@immutable
class AiPairBalance {
  const AiPairBalance(this.unmatchedOpens, this.unmatchedCloses);

  /// 多了左半边、等不到右半边的次数。
  final int unmatchedOpens;

  /// 多了右半边、找不到左半边的次数。
  final int unmatchedCloses;

  /// 没有配上的总数。
  int get total => unmatchedOpens + unmatchedCloses;
}

/// 统计一段文字里没有被配上的引号与括号。
///
/// 每一对括号单独用栈计数：左边出现就等着右边，右边没有对应的左边
/// 就算缺口，左右写反了同样算缺口。
/// 这样「把引号换成另一种引号」不会被误判成破坏了配对。
AiPairBalance aiPairBalance(String text) {
  final depth = List<int>.filled(kAiPunctuationPairs.length, 0);
  var closes = 0;
  for (var index = 0; index < text.length; index++) {
    final role = _pairRoles[text.codeUnitAt(index)];
    if (role == null) continue;
    if (role > 0) {
      depth[role - 1]++;
    } else {
      final pair = -role - 1;
      if (depth[pair] > 0) {
        depth[pair]--;
      } else {
        closes++;
      }
    }
  }
  var opens = 0;
  for (final value in depth) {
    opens += value;
  }
  return AiPairBalance(opens, closes);
}

/// 分析一章正文里的标点与符号问题。
///
/// [paragraphs] 与 [AiChapterSnapshot.paragraphs] 一致：按章节顺序给出每段
/// 正文。返回的每条结果都指向具体的段落与偏移。
AiPunctuationReport analyzeAiPunctuation(List<String> paragraphs) {
  final issues = <AiPunctuationIssue>[];
  final slicers = <_ContextSlicer>[];
  for (var index = 0; index < paragraphs.length; index++) {
    final paragraph = paragraphs[index];
    final slicer = _ContextSlicer(paragraph);
    slicers.add(slicer);
    issues
      ..addAll(_halfWidthIssues(paragraph, index, slicer))
      ..addAll(_repeatedIssues(paragraph, index, slicer))
      ..addAll(_halfWidthSpaceIssues(paragraph, index, slicer));
  }
  // 引号/括号按整章配对（跨段对白合法），与校验器 `_brokenQuotePairs` 同口径。
  issues.addAll(_unbalancedIssues(paragraphs, slicers));
  issues.sort((a, b) {
    final byParagraph = a.paragraphIndex.compareTo(b.paragraphIndex);
    return byParagraph != 0 ? byParagraph : a.start.compareTo(b.start);
  });
  return AiPunctuationReport(List.unmodifiable(issues));
}

/// 把检测结果渲染成给模型看的提示词行。
List<String> aiPunctuationHintLines(
  AiPunctuationReport report, {
  int maxItems = 12,
  int maxExcerpt = 24,
}) {
  if (report.isEmpty) return const [];
  final lines = <String>[];
  for (final issue in report.issues.take(maxItems)) {
    final trimmed = issue.text.trim();
    final excerpt = trimmed.isNotEmpty ? trimmed : issue.context.trim();
    // 按字素簇截断，避免切断代理对（如 emoji）。
    final chars = excerpt.characters;
    final clipped = chars.length > maxExcerpt
        ? '…${chars.take(maxExcerpt)}'
        : excerpt;
    lines.add(
      '${lines.length + 1}. 【${_kindLabels[issue.kind]}】'
      '第${issue.paragraphIndex + 1}段「$clipped」'
      '${issue.detail}。',
    );
  }
  final rest = report.issues.length - lines.length;
  if (rest > 0) {
    lines.add('（还有 $rest 处未列出。）');
  }
  return lines;
}

const Map<AiPunctuationKind, String> _kindLabels = {
  AiPunctuationKind.halfWidthPunctuation: '半角标点',
  AiPunctuationKind.repeatedPunctuation: '重复标点',
  AiPunctuationKind.unbalancedPair: '引号不配对',
  AiPunctuationKind.halfWidthSpace: '半角空格',
};

/// 中文里用了半角标点。
List<AiPunctuationIssue> _halfWidthIssues(
  String paragraph,
  int paragraphIndex,
  _ContextSlicer slicer,
) {
  final issues = <AiPunctuationIssue>[];
  for (var index = 0; index < paragraph.length; index++) {
    final unit = paragraph.codeUnitAt(index);
    if (!_halfWidthPunctuationUnits.contains(unit)) continue;
    final previousCjk = _isCjkRune(_runeBefore(paragraph, index));
    final nextCjk = _isCjkRune(_runeAt(paragraph, index + 1));
    // 数字和英文里的半角标点是正常的，只在汉字边上才算混用。
    if (!previousCjk && !nextCjk) continue;
    final char = String.fromCharCode(unit);
    issues.add(
      AiPunctuationIssue(
        kind: AiPunctuationKind.halfWidthPunctuation,
        paragraphIndex: paragraphIndex,
        start: index,
        end: index + 1,
        text: char,
        detail: '中文里用了半角标点「$char」',
        context: slicer.context(index, index + 1),
      ),
    );
  }
  return issues;
}

/// 同一个标点连着出现。
///
/// 连续多个相同标点合并成一条问题，避免「！！！」这类串在两两比较时重叠
/// 上报多条。
List<AiPunctuationIssue> _repeatedIssues(
  String paragraph,
  int paragraphIndex,
  _ContextSlicer slicer,
) {
  final issues = <AiPunctuationIssue>[];
  var index = 0;
  while (index + 1 < paragraph.length) {
    final firstUnit = paragraph.codeUnitAt(index);
    if (!(_cjkPunctuationUnits.contains(firstUnit) ||
            _halfWidthPunctuationUnits.contains(firstUnit)) ||
        _repeatAllowedUnits.contains(firstUnit)) {
      index++;
      continue;
    }
    // 成对符号的右半边连着出现是合法的嵌套闭合，例如「（外层（内层））」；
    // 连续三个及以上的英文句点也是省略号写法，都不算标点重复。
    final pairRole = _pairRoles[firstUnit];
    if (pairRole != null && pairRole < 0) {
      index++;
      continue;
    }
    var end = index + 1;
    while (end < paragraph.length && paragraph.codeUnitAt(end) == firstUnit) {
      end++;
    }
    final runLength = end - index;
    if (runLength < 2) {
      index++;
      continue;
    }
    if (firstUnit == 0x2E && runLength >= 3) {
      index = end;
      continue;
    }
    final run = paragraph.substring(index, end);
    issues.add(
      AiPunctuationIssue(
        kind: AiPunctuationKind.repeatedPunctuation,
        paragraphIndex: paragraphIndex,
        start: index,
        end: end,
        text: run,
        detail: '标点「$run」重复了',
        context: slicer.context(index, end),
      ),
    );
    index = end;
  }
  return issues;
}

/// 引号或括号没有配对。
///
/// 按**整章**判：中文小说常见的跨段对白（上一段以「“」开头不收尾，下一段
/// 再以「“」开头、到该段末尾才「”」收尾）在全章是配对的；逐段判会把它误报
/// 成缺口，再诱导模型擅自补一个右引号。口径与校验器 `_brokenQuotePairs`
/// 保持一致。
List<AiPunctuationIssue> _unbalancedIssues(
  List<String> paragraphs,
  List<_ContextSlicer> slicers,
) {
  final issues = <AiPunctuationIssue>[];
  // 去掉左侧空白后的段首文本只算一次：跨段对白判断与段首引号定位都依赖它。
  final trimmedLeft = [
    for (final paragraph in paragraphs) paragraph.trimLeft(),
  ];
  final pairCount = kAiPunctuationPairs.length;
  for (
    var paragraphIndex = 0;
    paragraphIndex < paragraphs.length;
    paragraphIndex++
  ) {
    final paragraph = paragraphs[paragraphIndex];
    final slicer = slicers[paragraphIndex];
    final stacks = <List<int>>[
      for (var pair = 0; pair < pairCount; pair++) <int>[],
    ];
    final orphans = <List<int>>[
      for (var pair = 0; pair < pairCount; pair++) <int>[],
    ];
    // 一次扫描同时维护所有符号对的栈，不再每对符号重扫一遍。
    //
    // 各符号对独立计数，不校验混合嵌套顺序（例如「（」内套「【」是否
    // 正确闭合）：这是与校验器 `_brokenQuotePairs` 一致的启发式取舍，
    // 只关心每种符号自身的左右配对数量。
    for (var index = 0; index < paragraph.length; index++) {
      final role = _pairRoles[paragraph.codeUnitAt(index)];
      if (role == null) continue;
      final pair = role > 0 ? role - 1 : -role - 1;
      if (role > 0) {
        stacks[pair].add(index);
      } else if (stacks[pair].isEmpty) {
        orphans[pair].add(index);
      } else {
        stacks[pair].removeLast();
      }
    }
    final leadingIndex = paragraph.length - trimmedLeft[paragraphIndex].length;
    final nextTrimmed = paragraphIndex + 1 < paragraphs.length
        ? trimmedLeft[paragraphIndex + 1]
        : null;
    for (var pairIndex = 0; pairIndex < pairCount; pairIndex++) {
      final pair = kAiPunctuationPairs[pairIndex];
      final open = pair[0];
      final close = pair[1];
      for (final index in orphans[pairIndex]) {
        issues.add(
          _unbalancedIssue(
            slicer: slicer,
            paragraphIndex: paragraphIndex,
            index: index,
            text: close,
            detail: '「$close」没有配对的「$open」',
          ),
        );
      }
      // 跨段对白：段尾悬着一个起头的开头引号，且下一段也以它起头——合法。
      // 仅引号类对子适用，括号必须逐段严格配对。
      final pending = stacks[pairIndex];
      final isDialoguePair = _dialogueOpenUnits.contains(open.codeUnitAt(0));
      final leadingOpen = trimmedLeft[paragraphIndex].startsWith(open)
          ? leadingIndex
          : -1;
      final continuesDialogue =
          isDialoguePair &&
          pending.length == 1 &&
          pending.first == leadingOpen &&
          nextTrimmed != null &&
          nextTrimmed.startsWith(open);
      if (continuesDialogue) continue;
      for (final index in pending) {
        issues.add(
          _unbalancedIssue(
            slicer: slicer,
            paragraphIndex: paragraphIndex,
            index: index,
            text: open,
            detail: '「$open」没有配对的「$close」',
          ),
        );
      }
    }
  }
  return issues;
}

AiPunctuationIssue _unbalancedIssue({
  required _ContextSlicer slicer,
  required int paragraphIndex,
  required int index,
  required String text,
  required String detail,
}) {
  return AiPunctuationIssue(
    kind: AiPunctuationKind.unbalancedPair,
    paragraphIndex: paragraphIndex,
    start: index,
    end: index + 1,
    text: text,
    detail: detail,
    context: slicer.context(index, index + 1),
  );
}

/// 汉字或中文标点之间有半角空格。
///
/// 以连续空格的整段为单位扫描：两个及以上连续空格逐个检查时每侧都是
/// 空格，会整段漏报。
List<AiPunctuationIssue> _halfWidthSpaceIssues(
  String paragraph,
  int paragraphIndex,
  _ContextSlicer slicer,
) {
  final issues = <AiPunctuationIssue>[];
  var index = 0;
  while (index < paragraph.length) {
    if (paragraph.codeUnitAt(index) != 0x20) {
      index++;
      continue;
    }
    final start = index;
    while (index < paragraph.length && paragraph.codeUnitAt(index) == 0x20) {
      index++;
    }
    final end = index;
    final previous = _runeBefore(paragraph, start);
    final next = _runeAt(paragraph, end);
    // 数字和英文旁边留空格是排版，不算问题。
    if (!_isCjkLikeUnit(previous) || !_isCjkLikeUnit(next)) continue;
    final run = paragraph.substring(start, end);
    issues.add(
      AiPunctuationIssue(
        kind: AiPunctuationKind.halfWidthSpace,
        paragraphIndex: paragraphIndex,
        start: start,
        end: end,
        text: run,
        detail: '汉字或中文标点之间有了半角空格',
        context: slicer.context(start, end),
      ),
    );
  }
  return issues;
}

/// 汉字或中文标点。
bool _isCjkLikeUnit(int unit) =>
    _isCjkRune(unit) || _cjkPunctuationUnits.contains(unit);

/// 取 [index] 前一个完整码点，越界返回 -1。
int _runeBefore(String text, int index) {
  if (index <= 0) return -1;
  final low = text.codeUnitAt(index - 1);
  if (_isLowSurrogate(low) && index >= 2) {
    final high = text.codeUnitAt(index - 2);
    if (_isHighSurrogate(high)) return _combineSurrogates(high, low);
  }
  return low;
}

/// 取从 [index] 开始的完整码点，越界返回 -1。
int _runeAt(String text, int index) {
  if (index < 0 || index >= text.length) return -1;
  final high = text.codeUnitAt(index);
  if (_isHighSurrogate(high) && index + 1 < text.length) {
    final low = text.codeUnitAt(index + 1);
    if (_isLowSurrogate(low)) return _combineSurrogates(high, low);
  }
  return high;
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

int _combineSurrogates(int high, int low) =>
    0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00);

bool _isCjkRune(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    (rune >= 0xF900 && rune <= 0xFAFF) ||
    (rune >= 0x20000 && rune <= 0x2FA1F);

/// 截取问题位置附近的小段正文，复用同一段的字素簇边界。
///
/// 起止位置对齐到字素簇边界，避免从代理对（如 emoji）或组合字符中间切开。
class _ContextSlicer {
  _ContextSlicer(this.paragraph);

  final String paragraph;
  List<int>? _boundaries;

  List<int> _offsets() {
    final cached = _boundaries;
    if (cached != null) return cached;
    final offsets = <int>[0];
    var cursor = 0;
    for (final cluster in paragraph.characters) {
      cursor += cluster.length;
      offsets.add(cursor);
    }
    return _boundaries = offsets;
  }

  String context(int start, int end) {
    const radius = 8;
    final from = start - radius < 0 ? 0 : start - radius;
    final to = end + radius > paragraph.length
        ? paragraph.length
        : end + radius;
    final offsets = _offsets();
    final safeFrom = _floorBoundary(offsets, from);
    final safeTo = _ceilBoundary(offsets, to);
    return paragraph.substring(safeFrom, safeTo);
  }

  static int _floorBoundary(List<int> offsets, int value) {
    var low = 0;
    var high = offsets.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (offsets[mid] <= value) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return offsets[low];
  }

  static int _ceilBoundary(List<int> offsets, int value) {
    var low = 0;
    var high = offsets.length - 1;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (offsets[mid] >= value) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return offsets[low];
  }
}
