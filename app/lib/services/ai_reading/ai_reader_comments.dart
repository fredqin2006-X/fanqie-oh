/// 读者反馈的数据结构。
///
/// 这里只放纯数据，不依赖网络：评论正文由 [AiCommentQuote] 带进来，
/// [AiCommentHint] 落到正文的具体位置（面板用），[AiReaderComment] 是
/// 交给模型的那一份。真正去拉评论的部分在 `ai_comment_hints.dart`。
library;

import 'package:characters/characters.dart';

import '../../models/comment_identity.dart';

/// 一条读者反馈：读者对某一段的留言。
class AiCommentQuote {
  const AiCommentQuote({
    required this.paragraphIndex,
    required this.text,
    this.userId = '',
  });

  /// 评论挂在哪一段（上游段评编号，见 `ChapterParagraph.paraIndex`）。
  final int paragraphIndex;

  /// 评论正文。
  final String text;

  /// 发这条评论的账号 id。
  ///
  /// 「是不是本书作者」不能看上游的 `is_author` 标志：那个标志只说明评论者
  /// 在某本书里挂过作者标签，别的书的作者同样是 true。真正的判断要拿本书
  /// 作者账号来比（见 `sameCommentAccount`），拿不到本书作者账号时就不标注。
  final String userId;
}

/// 一条读者反馈候选：读者在评论里引用了本章的某一段原文。
class AiCommentHint {
  const AiCommentHint({
    required this.paragraphIndex,
    required this.start,
    required this.end,
    required this.quoted,
    required this.comment,
    this.isAuthor = false,
  });

  /// 引用落在正文第几段。
  final int paragraphIndex;

  /// 引用在段落内的起点（含）。
  final int start;

  /// 引用在段落内的终点（不含）。
  final int end;

  /// 命中的原文片段。
  final String quoted;

  /// 评论正文。
  final String comment;

  /// 评论是不是这本书的作者写的。
  final bool isAuthor;

  /// 用于在正文里查找这段引用。
  String get searchText => quoted.trim();
}

/// 一条交给模型的读者留言。
///
/// 与 [AiCommentHint] 的区别：模型要看到**全部**留言，不只是引文能唯一
/// 命中的那些。读者报错时未必会规规矩矩引一句原文，那种留言同样有用，
/// 只是没有可定位的引文——这时 [quoted] 为空，只带段号与留言正文。
class AiReaderComment {
  const AiReaderComment({
    required this.paragraphIndex,
    required this.comment,
    this.quoted = '',
    this.start = -1,
    this.end = -1,
    this.isAuthor = false,
  });

  /// 留言指向正文第几段（统一为快照段落下标，从 0 开始）。
  ///
  /// 命中了引文时是引文所在的那一段；否则是读者留言挂上去的那一段，
  /// 经上游编号映射后的快照下标。无法映射时为 -1，提示词里会省略段号。
  final int paragraphIndex;

  /// 留言正文。
  final String comment;

  /// 命中的原文引文；没有唯一命中时为空。
  final String quoted;

  /// 引文在段落内的起点（含）；没有引文时是 -1。
  final int start;

  /// 引文在段落内的终点（不含）；没有引文时是 -1。
  final int end;

  /// 留言是不是这本书的作者写的。
  final bool isAuthor;

  /// 有没有命中原文引文。
  bool get hasQuote => quoted.isNotEmpty;
}

/// 引用的最短长度。太短的片段在正文里到处都有，定位不到具体位置。
const int kAiCommentHintMinLength = 4;

/// 引用的最长长度。再长多半是整句复述，交给模型判断更合适。
const int kAiCommentHintMaxLength = 12;

/// 面板一章最多列出多少条候选。
const int kAiCommentHintMaxCount = 20;

/// 一章最多去拉多少个有评论的段落。
const int kAiCommentHintMaxParagraphs = 4;

/// 交给模型的那一份，一章最多带多少条留言。
const int kAiReaderCommentMaxCount = 12;

/// 一次校对最多去拉多少个有评论的段落。
///
/// 比面板多取几段：模型是来找错的，漏掉的段落就是漏掉的线索；面板是展示，
/// 少几条无妨。
const int kAiCommentFetchMaxParagraphs = 8;

/// 引文匹配时最多看评论的前多少个字符（按字素簇计）。
///
/// 段评正文可能很长，滑窗只从开头找引用片段；超出部分不参与匹配，避免
/// 长评论在阅读页主 isolate 上放大同步匹配开销。
const int kAiCommentMatchMaxChars = 200;

/// 单条评论正文保留的最大字符数（按字素簇计），避免超长评论进入缓存与提示词。
const int kAiCommentMaxTextChars = 500;

/// 清洗读者评论正文：把换行、制表符折叠成空格，去掉控制字符。
///
/// 评论是第三方文本，直接拼进 system 提示词时换行可以伪造列表项或
/// 协议段，因此进入提示词前统一压成单行。
String aiSanitizeCommentText(String text) {
  final buffer = StringBuffer();
  var pendingSpace = false;
  for (final rune in text.runes) {
    final isWhitespace =
        rune == 0x0A ||
        rune == 0x0D ||
        rune == 0x09 ||
        rune == 0x20 ||
        rune == 0x3000 ||
        rune == 0xA0;
    if (isWhitespace) {
      pendingSpace = buffer.isNotEmpty;
      continue;
    }
    if (rune < 0x20 || rune == 0x7F) continue;
    if (pendingSpace) {
      buffer.write(' ');
      pendingSpace = false;
    }
    buffer.writeCharCode(rune);
  }
  return buffer.toString().trim();
}

/// 截断过长的评论正文；按字素簇计数，避免切断 emoji 等代理对。
String aiClipCommentText(String text) {
  // 字素簇数不会超过码元数：短评论不用拆字素簇。
  if (text.length <= kAiCommentMaxTextChars) return text;
  final chars = text.characters;
  if (chars.length <= kAiCommentMaxTextChars) return text;
  return chars.take(kAiCommentMaxTextChars).toString();
}

/// 各段在整章正文里的起点偏移。
List<int> aiParagraphStarts(List<String> paragraphs) {
  final starts = <int>[];
  var offset = 0;
  for (final paragraph in paragraphs) {
    starts.add(offset);
    offset += paragraph.length + 1;
  }
  return starts;
}

/// 偏移量落在哪一段：返回最后一个起始位置不超过 `offset` 的段落下标；
/// 早于第一段起点时返回 -1。调用方需自行判断 `offset` 是否已越过该段末尾
/// （段落之间的换行符属于前一段的下标范围）。
int aiParagraphOf(List<int> starts, int offset) {
  var low = 0;
  var high = starts.length - 1;
  var result = -1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (starts[mid] <= offset) {
      result = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return result;
}

/// 评论里引用的原文片段在正文里的位置。
///
/// 长的窗口先找：同一处引用，窗口越长定位越准。已经占用的片段不再重复。
/// [hitCache] 可跨多条评论复用窗口→唯一命中位置的映射，避免重复 indexOf。
/// 评论只取前 [kAiCommentMatchMaxChars] 个字素簇参与匹配，防止超长段评
/// 在主 isolate 上做无界的同步滑窗。
List<({int start, int length})> aiQuotedRanges(
  String comment,
  String body,
  int minLength,
  int maxLength, {
  Map<String, int>? hitCache,
}) {
  // 记录前 kAiCommentMatchMaxChars 个字素簇各自的 UTF-16 边界，窗口直接用
  // substring 截取，避免每个候选窗口都 sublist + join 重新拼字符串。
  final offsets = <int>[0];
  var cursor = 0;
  for (final cluster in comment.characters) {
    if (offsets.length > kAiCommentMatchMaxChars) break;
    cursor += cluster.length;
    offsets.add(cursor);
  }
  final graphemeCount = offsets.length - 1;
  final ranges = <({int start, int length})>[];
  // 已接受片段在评论里的坐标（字素簇下标）：落在其中的窗口不必再查。
  final accepted = <({int start, int end})>[];
  for (var length = maxLength; length >= minLength; length--) {
    for (var index = 0; index + length <= graphemeCount; index++) {
      final end = index + length;
      if (accepted.any((range) => index < range.end && range.start < end)) {
        continue;
      }
      final windowStart = offsets[index];
      final windowEnd = offsets[end];
      final window = comment.substring(windowStart, windowEnd);
      if (window.contains('\n')) continue;
      if (window.trim() != window) continue;
      final int hit;
      final cached = hitCache?[window];
      if (cached != null) {
        hit = cached;
      } else {
        hit = _uniqueHit(body, window);
        if (hitCache != null && hitCache.length < 4096) {
          hitCache[window] = hit;
        }
      }
      if (hit < 0) continue;
      // 下游用 UTF-16 偏移从段落切引文，因此这里记录窗口的 code unit 长度。
      final range = (start: hit, length: windowEnd - windowStart);
      if (ranges.any((other) => _overlaps(other, range))) continue;
      ranges.add(range);
      accepted.add((start: index, end: end));
    }
  }
  return ranges;
}

/// 把评论整理成交给模型的那一份。
///
/// 每条留言都保留：命中了原文引文就带上引文与它的位置，没命中就只带段号。
/// 命中零次说明读者没有引原文（或者引得太短），这类留言同样要送到模型眼前。
/// [upstreamParaIndexMap] 把上游段评编号换算成快照段落下标；传了映射但
/// 映射不到时，未命中引文的留言段号记为 -1，提示词会省略段号，避免指向
/// 错误段落。
List<AiReaderComment> buildAiReaderComments({
  required List<String> paragraphs,
  required List<AiCommentQuote> quotes,
  Map<int, int>? upstreamParaIndexMap,
  String bookAuthorId = '',
  int minLength = kAiCommentHintMinLength,
  int maxLength = kAiCommentHintMaxLength,
  int maxCount = kAiReaderCommentMaxCount,
}) {
  if (quotes.isEmpty) return const [];
  final body = paragraphs.join('\n');
  final starts = aiParagraphStarts(paragraphs);
  final comments = <AiReaderComment>[];
  final hitCache = <String, int>{};
  final prepared = <({AiCommentQuote quote, String text})>[];
  for (final quote in quotes) {
    final rawText = aiSanitizeCommentText(quote.text);
    if (rawText.isEmpty) continue;
    prepared.add((quote: quote, text: aiClipCommentText(rawText)));
  }
  for (final item in _roundRobinByParagraph(
    prepared,
    maxCount,
    (entry) => entry.quote.paragraphIndex,
  )) {
    final quote = item.quote;
    final text = item.text;
    var quoted = '';
    var start = -1;
    var end = -1;
    var paragraphIndex = upstreamParaIndexMap == null
        ? quote.paragraphIndex
        : upstreamParaIndexMap[quote.paragraphIndex] ?? -1;
    for (final match in aiQuotedRanges(
      text,
      body,
      minLength,
      maxLength,
      hitCache: hitCache,
    )) {
      final index = aiParagraphOf(starts, match.start);
      if (index < 0) continue;
      final localStart = match.start - starts[index];
      final localEnd = localStart + match.length;
      if (localEnd > paragraphs[index].length) continue;
      quoted = paragraphs[index].substring(localStart, localEnd);
      start = localStart;
      end = localEnd;
      paragraphIndex = index;
      break;
    }
    comments.add(
      AiReaderComment(
        paragraphIndex: paragraphIndex,
        comment: text,
        quoted: quoted,
        start: start,
        end: end,
        isAuthor: sameCommentAccount(quote.userId, bookAuthorId),
      ),
    );
  }
  return List.unmodifiable(comments);
}

/// 按段落轮流取样：热门段落不会把名额吃满。
///
/// 段评是按段落去取的，一个热门段落可能挂着几十条留言。按顺序截断会让第一
/// 段把名额吃光，其它段落一句也进不来，模型看到的反馈就只剩一个段落的。
/// 轮流取样让每个有留言的段落都有机会出现。
List<T> _roundRobinByParagraph<T>(
  List<T> items,
  int maxCount,
  int Function(T item) paragraphOf,
) {
  if (items.length <= maxCount) return items;
  final groups = <int, List<T>>{};
  final order = <int>[];
  for (final item in items) {
    final key = paragraphOf(item);
    if (!groups.containsKey(key)) {
      groups[key] = [];
      order.add(key);
    }
    groups[key]!.add(item);
  }
  final picked = <T>[];
  var round = 0;
  while (picked.length < maxCount) {
    var added = false;
    for (final key in order) {
      final group = groups[key]!;
      if (round >= group.length) continue;
      picked.add(group[round]);
      added = true;
      if (picked.length >= maxCount) break;
    }
    if (!added) break;
    round++;
  }
  return picked;
}

/// 片段在正文里的唯一命中位置；命中零次或多次都返回 -1。
int _uniqueHit(String body, String window) {
  final first = body.indexOf(window);
  if (first < 0) return -1;
  if (body.indexOf(window, first + 1) >= 0) return -1;
  return first;
}

bool _overlaps(({int start, int length}) a, ({int start, int length}) b) =>
    a.start < b.start + b.length && b.start < a.start + a.length;
