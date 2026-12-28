import 'dart:convert';

import 'package:characters/characters.dart';

import 'ai_models.dart';
import 'ai_punctuation.dart';
import 'ai_text_quality.dart';

/// 修改改动了数字本身或紧跟在数字后的单个字符时使用的错误码。修复轮会点名
/// 该错误码，让模型放弃这类修改而不是重写它。
const String kAiTermDigitMutatedCode = 'TERM_DIGIT_MUTATED';

/// 修改让正文出现重复句时使用的错误码。模型可以修复已有的重复句，但不得
/// 制造新的重复。
const String kAiRepeatCreatedCode = 'REPEAT_EDIT_CREATED';

/// 修改让相邻两句用几乎相同的措辞说同一件事时使用的错误码。判定阈值比本地
/// 报告更严格，因此合法的改写不会被拦下。
const String kAiRedundantCreatedCode = 'REDUNDANT_EDIT_CREATED';

/// 修改导致引号或括号不配对时使用的错误码。
///
/// 整批修改会被拒绝：配对破损意味着读者会看到落单的引号，这比原本要修的
/// 错误更糟。
const String kAiQuoteUnbalancedCode = 'QUOTE_UNBALANCED';

/// 修改幅度过大、已经不算校对修复时使用的错误码。
const String kAiEditTooLargeCode = 'EDIT_TOO_LARGE';

/// 单条修改最多覆盖多少个字符。
const int kAiEditMaxCoveredChars = 60;

/// 长句局部校对时最多覆盖多少个字符。
///
/// 长句里只改个别错字时，为了唯一 `indexOf` 定位往往要带上一段上下文，
/// 覆盖范围会超过 [kAiEditMaxCoveredChars]；只要改动本身仍然集中，可以放宽到
/// 这个上限。
const int kAiEditMaxLocalCoveredChars = 120;

/// 长句局部校对时，前后改动各自最多涉及多少个字符。
const int kAiEditMaxLocalChangedChars = 12;

/// 纯删除最多覆盖多少个字符。
///
/// 删除整句重复需要带上足够长的上下文才能唯一定位，因此上限比改写更高。
const int kAiEditMaxDeletedChars = 120;

/// 单条修改最多新增多少个字符。
const int kAiEditMaxAddedChars = 20;

/// 单条修改最多可以膨胀为原文长度的多少倍。
const double kAiEditMaxExpansionRatio = 1.7;

/// 只有原文达到这个长度时才计算膨胀比例。
///
/// 短语通常加一两个字就能修好，两三个字的长度比例说明不了问题。
const int kAiEditMinRatioLength = 8;

/// 短原文（不足 [kAiEditMinRatioLength] 字）最多允许新增多少个字符。
///
/// 短句仍受 [kAiEditMaxAddedChars] 的宽松上限约束时，一个字可以被扩写成
/// 二十多个字，已经不算局部校对。短原文改用更严格的上限（仍要容纳把短句
/// 改写成完整重复句以便被重复护栏识别这类测试/真实场景）。
const int kAiEditSmallMaxAddedChars = 12;

/// 判定冗余归因时，replacement 至少要有多长才允许按文本包含关系归因。
///
/// 单字或很短的替换很容易碰巧出现在同段的任意句子里，按 contains 归因
/// 会把不相关的编辑一并剔除。
const int kAiRedundantAttributionMinLength = 6;

/// 拆分并归一化后的一句话：原文、归一化文本、所属段落与段内偏移。
typedef _SentenceEntry = AiSentenceEntry;

/// 模型修改的严格解析器与定位器。所有错误都会被收集；任一无效修改会导致
/// 整批拒绝，但调用方仍能拿到完整错误列表用于修复轮。
class AiValidator {
  const AiValidator({
    this.maxEdits = 512,
    this.maxInputBytes = 128 * 1024,
    this.guardNumberTerms = true,
    this.guardEditSize = true,
  });

  final int maxEdits;
  final int maxInputBytes;

  /// 保护数字及紧跟在数字后的术语。展示层回放用户认可的修改时会关闭该
  /// 护栏：用户已经审过这些修改，护栏不得自行将其剔除。
  final bool guardNumberTerms;

  /// 限制单条修改的覆盖范围与新增长度。展示层回放用户认可的修改时会关闭
  /// 该护栏：在旧版更宽松上限下认可的修改，升级后仍应可见而不是消失。
  final bool guardEditSize;

  AiValidationResult validateContent(
    String content,
    AiChapterSnapshot snapshot,
  ) {
    if (content.trim().isEmpty) {
      return AiValidationResult.failure(const [
        AiValidationIssue(code: 'RESPONSE_EMPTY'),
      ]);
    }
    dynamic raw;
    try {
      raw = jsonDecode(content);
    } on FormatException catch (error) {
      return AiValidationResult.failure([
        AiValidationIssue(
          code: 'JSON_PARSE_FAILED',
          path: r'$',
          start: error.offset,
        ),
      ]);
    }
    final map = _asMap(raw);
    if (map == null) {
      return AiValidationResult.failure(const [
        AiValidationIssue(code: 'ROOT_NOT_OBJECT'),
      ]);
    }
    final errors = <AiValidationIssue>[];
    for (final key in map.keys) {
      if (key != 'edits') {
        errors.add(AiValidationIssue(code: 'EXTRA_FIELD', path: '\$.$key'));
      }
    }
    if (!map.containsKey('edits')) {
      errors.add(
        const AiValidationIssue(code: 'EDITS_MISSING', path: r'$.edits'),
      );
      return AiValidationResult.failure(errors);
    }
    final rawEdits = map['edits'];
    if (rawEdits is! List) {
      errors.add(
        const AiValidationIssue(code: 'EDITS_NOT_ARRAY', path: r'$.edits'),
      );
      return AiValidationResult.failure(errors);
    }
    if (rawEdits.length > maxEdits) {
      errors.add(
        AiValidationIssue(
          code: 'TOO_MANY_EDITS',
          path: r'$.edits',
          occurrences: rawEdits.length,
        ),
      );
    }

    final edits = <AiRawEdit>[];
    final locations = <_Located>[];
    // 字素簇边界按需整章算一次，避免每条编辑都从头遍历请求正文。
    Set<int>? requestBoundaries;
    bool isRequestBoundary(int offset) {
      if (offset <= 0 || offset >= snapshot.requestText.length) return true;
      final boundaries = requestBoundaries ??= _graphemeBoundaryOffsets(
        snapshot.requestText,
      );
      return boundaries.contains(offset);
    }

    for (var i = 0; i < rawEdits.length; i++) {
      final item = _asMap(rawEdits[i]);
      final path = '\$.edits[$i]';
      if (item == null) {
        errors.add(
          AiValidationIssue(code: 'EDIT_NOT_OBJECT', path: path, editIndex: i),
        );
        continue;
      }
      for (final key in item.keys) {
        if (!const {
          'original',
          'replacement',
          'category',
          'reason',
        }.contains(key)) {
          errors.add(
            AiValidationIssue(
              code: 'EXTRA_FIELD',
              path: '$path.$key',
              editIndex: i,
            ),
          );
        }
      }
      final parsed = _parseEdit(item, path, i, errors);
      if (parsed == null) continue;
      edits.add(parsed);
      final original = parsed.original;
      if (original.contains('\n')) {
        errors.add(
          AiValidationIssue(
            code: 'PARAGRAPH_BREAK',
            editIndex: i,
            detailKey: 'original contains newline',
          ),
        );
        continue;
      }
      if (!_isWellFormedUtf16(original) ||
          !_isWellFormedUtf16(parsed.replacement)) {
        errors.add(
          AiValidationIssue(code: 'UNICODE_BOUNDARY_INVALID', editIndex: i),
        );
        continue;
      }
      final found = <int>[];
      var from = 0;
      while (true) {
        final at = snapshot.requestText.indexOf(original, from);
        if (at < 0) break;
        found.add(at);
        from = at + 1;
        if (found.length > 64) break;
      }
      if (found.isEmpty) {
        errors.add(
          AiValidationIssue(
            code: 'ORIGINAL_NOT_FOUND',
            editIndex: i,
            detailKey: _clipDetailKey(original),
          ),
        );
        continue;
      }
      if (found.length != 1) {
        errors.add(
          AiValidationIssue(
            code: 'ORIGINAL_NOT_UNIQUE',
            editIndex: i,
            occurrences: found.length,
          ),
        );
        continue;
      }
      final start = found.single;
      final end = start + original.length;
      final paragraph = snapshot.paragraphIndexAt(start);
      if (paragraph == null) {
        errors.add(
          AiValidationIssue(
            code: 'EDIT_OUT_OF_RANGE',
            editIndex: i,
            start: start,
            end: end,
          ),
        );
        continue;
      }
      final paragraphEnd = snapshot.paragraphEnd(paragraph);
      if (end > paragraphEnd) {
        errors.add(
          AiValidationIssue(
            code: 'PARAGRAPH_BREAK',
            editIndex: i,
            start: start,
            end: end,
          ),
        );
        continue;
      }
      if (!isRequestBoundary(start) || !isRequestBoundary(end)) {
        errors.add(
          AiValidationIssue(
            code: 'UNICODE_BOUNDARY_INVALID',
            editIndex: i,
            start: start,
            end: end,
          ),
        );
        continue;
      }
      if (original == parsed.replacement) {
        errors.add(
          AiValidationIssue(
            code: 'UNCHANGED_EDIT',
            editIndex: i,
            start: start,
            end: end,
          ),
        );
        continue;
      }
      if (guardNumberTerms &&
          !_isCensoredRecovery(parsed.category, original, parsed.replacement) &&
          _mutatesNumberOrTerm(
            original: original,
            replacement: parsed.replacement,
            source: snapshot.requestText,
            start: start,
          )) {
        errors.add(
          AiValidationIssue(
            code: kAiTermDigitMutatedCode,
            editIndex: i,
            start: start,
            end: end,
            detailKey: _clipDetailKey(original),
          ),
        );
        continue;
      }
      if (guardEditSize &&
          !_isCensoredRecovery(parsed.category, original, parsed.replacement) &&
          _editTooLarge(original, parsed.replacement)) {
        errors.add(
          AiValidationIssue(
            code: kAiEditTooLargeCode,
            editIndex: i,
            start: start,
            end: end,
            detailKey: _clipDetailKey(original),
          ),
        );
        continue;
      }
      locations.add(
        _Located(
          editIndex: i,
          start: start,
          end: end,
          paragraphIndex: paragraph,
          blockIndex: snapshot.paragraphBlockIndices[paragraph],
          edit: parsed,
        ),
      );
    }

    locations.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      return byStart != 0 ? byStart : a.end.compareTo(b.end);
    });
    for (var i = 0; i < locations.length; i++) {
      for (var j = i + 1; j < locations.length; j++) {
        final a = locations[i];
        final b = locations[j];
        if (b.start >= a.end) break;
        final same = a.start == b.start && a.end == b.end;
        errors.add(
          AiValidationIssue(
            code: same ? 'DUPLICATE_EDIT' : 'EDIT_RANGES_OVERLAP',
            editIndices: [a.editIndex, b.editIndex],
            start: b.start,
            end: b.end,
          ),
        );
        if (same && a.edit.replacement != b.edit.replacement) {
          errors.add(
            AiValidationIssue(
              code: 'CONFLICTING_EDIT',
              editIndices: [a.editIndex, b.editIndex],
              start: b.start,
              end: b.end,
            ),
          );
        }
      }
    }

    if (errors.isNotEmpty) return AiValidationResult.failure(errors);

    // 没有有效修改时合成结果与原文一致，不可能产生新的重复、冗余或配对破损。
    if (locations.isEmpty) {
      return AiValidationResult.success(edits: const [], spans: const []);
    }

    final composed = _composeEdits(snapshot, locations);
    // 原文与修改后的句子列表只拆一次，重复句、相邻句冗余两个护栏共用。
    final originalSentences = aiSentences(snapshot.paragraphs);
    final composedSentences = aiSentences(composed.paragraphs);
    // 每条修改的 replacement 归一化也只算一次，两个护栏共用。
    final replacementNorms = <({int editIndex, String normalized})>[
      for (final location in locations)
        if (location.edit.replacement.isNotEmpty)
          (
            editIndex: location.editIndex,
            normalized: normalizeForCompare(location.edit.replacement),
          ),
    ];
    for (final duplicate in _newDuplicateSentences(
      snapshot,
      originalSentences,
      composedSentences,
      locations,
      replacementNorms,
    )) {
      errors.add(
        AiValidationIssue(
          code: kAiRepeatCreatedCode,
          editIndices: duplicate.editIndices,
          detailKey: duplicate.text,
        ),
      );
    }
    for (final redundant in _newRedundantPairs(
      snapshot,
      originalSentences,
      composedSentences,
      locations,
      replacementNorms,
    )) {
      errors.add(
        AiValidationIssue(
          code: kAiRedundantCreatedCode,
          editIndices: redundant.editIndices,
          detailKey: redundant.text,
        ),
      );
    }
    for (final broken in _brokenQuotePairs(
      snapshot,
      composed.paragraphs,
      locations,
    )) {
      errors.add(
        AiValidationIssue(
          code: kAiQuoteUnbalancedCode,
          editIndices: broken.editIndices,
          detailKey: broken.text,
        ),
      );
    }
    if (errors.isNotEmpty) return AiValidationResult.failure(errors);

    return AiValidationResult.success(
      edits: [for (final location in locations) location.edit],
      spans: composed.spans,
    );
  }

  AiRawEdit? _parseEdit(
    Map<String, dynamic> item,
    String path,
    int index,
    List<AiValidationIssue> errors,
  ) {
    AiValidationIssue issue(String code, [String? suffix]) => AiValidationIssue(
      code: code,
      path: suffix == null ? path : '$path.$suffix',
      editIndex: index,
    );
    final before = errors.length;
    for (final key in const ['original', 'replacement', 'category', 'reason']) {
      if (!item.containsKey(key)) errors.add(issue('FIELD_MISSING', key));
    }
    String? field(String key) {
      final value = item[key];
      if (value == null) return null;
      if (value is! String) {
        errors.add(issue('FIELD_NOT_STRING', key));
        return null;
      }
      return value;
    }

    final original = field('original');
    final replacement = field('replacement');
    final category = field('category');
    final reason = field('reason');
    if (original != null && original.isEmpty) {
      errors.add(issue('ORIGINAL_EMPTY'));
    }
    if (category != null && category.isEmpty) {
      errors.add(issue('CATEGORY_EMPTY'));
    }
    if (reason != null && reason.isEmpty) {
      errors.add(issue('REASON_EMPTY'));
    }
    if (errors.length != before ||
        original == null ||
        replacement == null ||
        category == null ||
        reason == null) {
      return null;
    }
    return AiRawEdit(
      original: original,
      replacement: replacement,
      category: category,
      reason: reason,
    );
  }

  /// 合成全部修改，返回修改片段与合成后的段落列表。
  ///
  /// 合成后的段落就是读者将看到的内容，因此重复检查拿它与原文比对。
  ({List<AiEditSpan> spans, List<String> paragraphs}) _composeEdits(
    AiChapterSnapshot snapshot,
    List<_Located> locations,
  ) {
    final byParagraph = <int, List<_Located>>{};
    for (final location in locations) {
      byParagraph.putIfAbsent(location.paragraphIndex, () => []).add(location);
    }
    final finalParagraphs = <String>[];
    final paragraphDisplayStarts = <int>[];
    var displayOffset = 0;
    for (var i = 0; i < snapshot.paragraphs.length; i++) {
      final source = snapshot.paragraphs[i];
      final edits = byParagraph[i];
      if (edits == null) {
        paragraphDisplayStarts.add(displayOffset);
        finalParagraphs.add(source);
        displayOffset += source.length + 1;
        continue;
      }
      edits.sort((a, b) => a.start.compareTo(b.start));
      final paragraphStart = snapshot.paragraphStart(i);
      final buffer = StringBuffer();
      var cursor = 0;
      for (final edit in edits) {
        final localStart = edit.start - paragraphStart;
        final localEnd = edit.end - paragraphStart;
        buffer
          ..write(source.substring(cursor, localStart))
          ..write(edit.edit.replacement);
        cursor = localEnd;
      }
      buffer.write(source.substring(cursor));
      paragraphDisplayStarts.add(displayOffset);
      finalParagraphs.add(buffer.toString());
      displayOffset += buffer.length + 1;
    }

    final spans = <AiEditSpan>[];
    for (final location in locations) {
      final localSourceStart =
          location.start - snapshot.paragraphStart(location.paragraphIndex);
      final paragraphEdits = byParagraph[location.paragraphIndex]!;
      var delta = 0;
      var displayLocalStart = localSourceStart;
      for (final other in paragraphEdits) {
        if (other.start >= location.start) break;
        delta += other.edit.replacement.length - (other.end - other.start);
      }
      displayLocalStart += delta;
      final displayStart =
          paragraphDisplayStarts[location.paragraphIndex] + displayLocalStart;
      spans.add(
        AiEditSpan(
          editIndex: location.editIndex,
          blockIndex: location.blockIndex,
          paragraphIndex: location.paragraphIndex,
          sourceStart: location.start,
          sourceEnd: location.end,
          displayStart: displayStart,
          displayEnd: displayStart + location.edit.replacement.length,
          original: location.edit.original,
          replacement: location.edit.replacement,
          category: location.edit.category,
          reason: location.edit.reason,
        ),
      );
    }
    spans.sort((a, b) => a.sourceStart.compareTo(b.sourceStart));
    return (spans: spans, paragraphs: finalParagraphs);
  }

  /// 修改制造出的重复句。
  ///
  /// 原文里本来就重复的句子可以继续重复；只有修改后出现次数变多的句子才算
  /// 缺陷。
  List<_NewDuplicate> _newDuplicateSentences(
    AiChapterSnapshot snapshot,
    List<_SentenceEntry> originalSentences,
    List<_SentenceEntry> composedSentences,
    List<_Located> locations,
    List<({int editIndex, String normalized})> replacementNorms,
  ) {
    final before = <String, int>{};
    for (final sentence in originalSentences) {
      before[sentence.normalized] = (before[sentence.normalized] ?? 0) + 1;
    }
    final after = <String, List<_SentenceEntry>>{};
    for (final sentence in composedSentences) {
      after.putIfAbsent(sentence.normalized, () => []).add(sentence);
    }
    final duplicates = <_NewDuplicate>[];
    for (final entry in after.entries) {
      if (entry.key.length < kAiTextQualityMinRepeatLength) continue;
      // 只出现一次不算重复；要比原文多出来才算。
      if (entry.value.length < 2) continue;
      if (entry.value.length <= (before[entry.key] ?? 0)) continue;
      final firstSentence = entry.value.first;
      final implicated = <int>{
        for (final item in replacementNorms)
          if (item.normalized.isNotEmpty && item.normalized.contains(entry.key))
            item.editIndex,
      };
      if (implicated.isEmpty) {
        // 删除或更短的替换不会把整句写进 replacement，退回到重复句所在
        // 段落里离该句最近的一条编辑，避免一次剔除整段的正确修改。
        final paragraphStart = snapshot.paragraphStart(
          firstSentence.paragraphIndex,
        );
        implicated.addAll(
          _singleImplicated(
            locations,
            paragraphIndex: firstSentence.paragraphIndex,
            start: paragraphStart + firstSentence.start,
            end: paragraphStart + firstSentence.end,
          ),
        );
      }
      duplicates.add(
        _NewDuplicate(
          text: _clipDetailKey(firstSentence.text),
          normalized: entry.key,
          paragraphIndex: firstSentence.paragraphIndex,
          editIndices: List.unmodifiable(implicated),
        ),
      );
      if (duplicates.length >= 3) break;
    }
    return duplicates;
  }

  /// 修改让相邻两句变成近乎照搬的重复表达。
  ///
  /// 只统计模型本轮修改造成的冗余：原文同一位置已经存在的近重复句对属于
  /// 既有问题，即使模型顺手修正了其中一句的错别字也不应拦截。阈值比本地
  /// 报告更严格，因为拦截规则不能误伤仅仅看起来相似的合法改写。
  List<_NewDuplicate> _newRedundantPairs(
    AiChapterSnapshot snapshot,
    List<_SentenceEntry> originalSentences,
    List<_SentenceEntry> composedSentences,
    List<_Located> locations,
    List<({int editIndex, String normalized})> replacementNorms,
  ) {
    final found = <_NewDuplicate>[];
    for (var i = 1; i < composedSentences.length; i++) {
      final previous = composedSentences[i - 1];
      final current = composedSentences[i];
      if (previous.paragraphIndex != current.paragraphIndex) continue;
      if (!_isRedundantPair(previous, current)) continue;
      if (_wasAlreadyRedundant(
        snapshot: snapshot,
        originalSentences: originalSentences,
        locations: locations,
        previous: previous,
        current: current,
      )) {
        continue;
      }
      final implicated = <int>{
        for (final item in replacementNorms)
          if (item.normalized.length >= kAiRedundantAttributionMinLength &&
              (previous.normalized.contains(item.normalized) ||
                  current.normalized.contains(item.normalized)))
            item.editIndex,
      };
      if (implicated.isEmpty) {
        // 删除或更短的替换不会出现在 current 里，退回到当前句子所在段落
        // 里离它最近的一条编辑。
        final paragraphStart = snapshot.paragraphStart(current.paragraphIndex);
        implicated.addAll(
          _singleImplicated(
            locations,
            paragraphIndex: current.paragraphIndex,
            start: paragraphStart + current.start,
            end: paragraphStart + current.end,
          ),
        );
      }
      found.add(
        _NewDuplicate(
          text: _clipDetailKey(current.text),
          normalized: current.normalized,
          paragraphIndex: current.paragraphIndex,
          editIndices: List.unmodifiable(implicated),
        ),
      );
      if (found.length >= 3) break;
    }
    return found;
  }

  static bool _isRedundantPair(
    _SentenceEntry previous,
    _SentenceEntry current,
  ) {
    if (current.normalized.length < kAiTextQualityMinRedundantLength) {
      return false;
    }
    if (previous.normalized.length < kAiTextQualityMinRedundantLength) {
      return false;
    }
    final run = aiLongestCommonSubstring(
      previous.normalized,
      current.normalized,
    );
    if (run.length < kAiTextQualityMinRedundantRun) return false;
    return run.length / current.normalized.length >=
        kAiTextQualityRedundantRunRatio;
  }

  /// 被标记的冗余句对在原文对应位置是否已经满足同样的冗余阈值。
  ///
  /// 修改后句子边界可能变化，因此先把句子在合成段落里的偏移按编辑还原回
  /// 原文偏移，再找重叠最多的原句：两者都对应原文相邻句时比较原句对。
  static bool _wasAlreadyRedundant({
    required AiChapterSnapshot snapshot,
    required List<_SentenceEntry> originalSentences,
    required List<_Located> locations,
    required _SentenceEntry previous,
    required _SentenceEntry current,
  }) {
    final paragraphIndex = current.paragraphIndex;
    final originalInParagraph = [
      for (final sentence in originalSentences)
        if (sentence.paragraphIndex == paragraphIndex) sentence,
    ];
    if (originalInParagraph.length < 2) return false;
    final edits = [
      for (final location in locations)
        if (location.paragraphIndex == paragraphIndex) location,
    ]..sort((a, b) => a.start.compareTo(b.start));
    // 本段没有改动时，修改后的相邻句对与原文完全一致。
    if (edits.isEmpty) return true;
    final paragraphStart = snapshot.paragraphStart(paragraphIndex);
    int? originalIndex(_SentenceEntry sentence) {
      final start = _mapComposedOffset(
        sentence.start,
        edits,
        paragraphStart,
        rightBias: true,
      );
      final end = _mapComposedOffset(
        sentence.end,
        edits,
        paragraphStart,
        rightBias: false,
      );
      return _bestOriginalSentence(originalInParagraph, start, end);
    }

    final previousIndex = originalIndex(previous);
    final currentIndex = originalIndex(current);
    if (previousIndex == null || currentIndex == null) return false;
    if (currentIndex <= previousIndex) return false;
    if (currentIndex != previousIndex + 1) {
      // 中间原句被纯删除完整删掉时，原文本就冗余的首尾两句会在合成文本里
      // 相邻；只要还有中间句残留，就仍按新造冗余拦截。
      for (var index = previousIndex + 1; index < currentIndex; index++) {
        if (!_sentenceRemovedByDeletion(
          originalInParagraph[index],
          edits,
          paragraphStart,
        )) {
          return false;
        }
      }
    }
    return _isRedundantPair(
      originalInParagraph[previousIndex],
      originalInParagraph[currentIndex],
    );
  }

  /// 原句是否被纯删除编辑完整覆盖。
  ///
  /// 替换型编辑即使删掉了大部分内容也不算纯删除，因为新写进来的文字可能
  /// 才是制造冗余的原因。
  static bool _sentenceRemovedByDeletion(
    _SentenceEntry sentence,
    List<_Located> edits,
    int paragraphStart,
  ) {
    final start = paragraphStart + sentence.start;
    final end = paragraphStart + sentence.end;
    if (end <= start) return true;
    var cursor = start;
    for (final edit in edits) {
      if (edit.edit.replacement.isNotEmpty) continue;
      if (edit.end <= cursor) continue;
      if (edit.start > cursor) return false;
      if (edit.end > cursor) cursor = edit.end;
      if (cursor >= end) return true;
    }
    return cursor >= end;
  }

  /// 把合成段落里的偏移按段落内编辑还原成原文偏移。
  ///
  /// [rightBias] 决定恰好落在纯删除边界时取删除前还是删除后的位置：句首
  /// 取删除后，句尾取删除前，避免跨到相邻原句上。
  static int _mapComposedOffset(
    int composedOffset,
    List<_Located> edits,
    int paragraphStart, {
    required bool rightBias,
  }) {
    var delta = 0;
    for (final edit in edits) {
      final localStart = edit.start - paragraphStart;
      final localEnd = edit.end - paragraphStart;
      final replacementLength = edit.edit.replacement.length;
      final composedStart = localStart + delta;
      final composedEnd = composedStart + replacementLength;
      if (composedOffset < composedStart) return composedOffset - delta;
      if (composedOffset == composedStart) {
        if (replacementLength == 0 && rightBias) return localEnd;
        return localStart;
      }
      if (composedOffset < composedEnd) {
        final offset = composedOffset - composedStart;
        final originalLength = localEnd - localStart;
        final clamped = offset < 0
            ? 0
            : offset > originalLength
            ? originalLength
            : offset;
        return localStart + clamped;
      }
      if (composedOffset == composedEnd) return localEnd;
      delta += replacementLength - (localEnd - localStart);
    }
    return composedOffset - delta;
  }

  static int? _bestOriginalSentence(
    List<_SentenceEntry> sentences,
    int start,
    int end,
  ) {
    final normalizedStart = start > end ? end : start;
    final normalizedEnd = start > end ? start : end;
    int? overlapIndex;
    var bestOverlap = 0;
    var nearestIndex = 0;
    var nearestDistance = 1 << 30;
    for (var index = 0; index < sentences.length; index++) {
      final sentence = sentences[index];
      final overlapStart = normalizedStart > sentence.start
          ? normalizedStart
          : sentence.start;
      final overlapEnd = normalizedEnd < sentence.end
          ? normalizedEnd
          : sentence.end;
      final overlap = overlapEnd - overlapStart;
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        overlapIndex = index;
      }
      final distance = normalizedEnd <= sentence.start
          ? sentence.start - normalizedEnd
          : normalizedStart >= sentence.end
          ? normalizedStart - sentence.end
          : 0;
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestIndex = index;
      }
    }
    if (overlapIndex != null) return overlapIndex;
    return sentences.isEmpty ? null : nearestIndex;
  }

  /// 定位不到直接编辑时只挑一个最相关的编辑作为兜底，避免展示层把整段或
  /// 整章的正确修改一并剔除。
  ///
  /// 同一段有多条编辑时优先选与 [start]..[end] 重叠或最近的一条；
  /// [allowFallback] 为 false 时找不到同段编辑就返回空，不跨段兜底。
  static List<int> _singleImplicated(
    List<_Located> locations, {
    int? paragraphIndex,
    int? start,
    int? end,
    bool allowFallback = true,
  }) {
    if (locations.isEmpty) return const [];
    final inParagraph = [
      for (final location in locations)
        if (paragraphIndex == null || location.paragraphIndex == paragraphIndex)
          location,
    ];
    if (inParagraph.isNotEmpty) {
      if (start == null || end == null) return [inParagraph.first.editIndex];
      return [_nearestLocation(inParagraph, start, end).editIndex];
    }
    if (!allowFallback || paragraphIndex == null) return const [];
    // 没有同段编辑时，只从段落距离最近的编辑里挑一条，避免指认无关段落。
    var nearestParagraphDistance = 1 << 30;
    var candidates = <_Located>[];
    for (final location in locations) {
      final distance = (location.paragraphIndex - paragraphIndex).abs();
      if (distance < nearestParagraphDistance) {
        nearestParagraphDistance = distance;
        candidates = [location];
      } else if (distance == nearestParagraphDistance) {
        candidates.add(location);
      }
    }
    if (start == null || end == null) return [candidates.first.editIndex];
    return [_nearestLocation(candidates, start, end).editIndex];
  }

  /// 距离相同时优先选起点离目标更近的一条，避免等距时按遍历序随意归属。
  static _Located _nearestLocation(
    List<_Located> locations,
    int start,
    int end,
  ) {
    var best = locations.first;
    var bestDistance = 1 << 30;
    var bestStartDistance = 1 << 30;
    for (final location in locations) {
      final overlapStart = start > location.start ? start : location.start;
      final overlapEnd = end < location.end ? end : location.end;
      final distance = overlapEnd >= overlapStart
          ? 0
          : overlapStart - overlapEnd;
      final startDistance = (location.start - start).abs();
      if (distance < bestDistance ||
          (distance == bestDistance && startDistance < bestStartDistance)) {
        best = location;
        bestDistance = distance;
        bestStartDistance = startDistance;
      }
    }
    return best;
  }

  /// 当修改改动了数字或紧跟在数字后的单个字符时返回 true。
  ///
  /// 受保护单元是一串数字加上它后面第一个非空白字符。数字和那个字符都必须
  /// 在修改后保留，因此「113魂力」不能变成「113分魂力」，而「3楼」仍可
  /// 变成「3 楼」。起点紧跟在数字后的片段同样受保护，避免单独修改这个
  /// 术语字符。
  ///
  /// 纯删除（[replacement] 为空）通常是删掉整句重复，即使原句含数字也应
  /// 放行；只保留“删掉紧跟在数字后的术语字符”这一局部保护。
  ///
  /// 只有字母和 CJK 字符算作紧跟数字的术语：数字周围的标点属于排版格式，
  /// 不是术语，因此不会拦截修改。
  static bool _mutatesNumberOrTerm({
    required String original,
    required String replacement,
    required String source,
    required int start,
  }) {
    // 只调整首尾空白（如「楼」→「 楼」）属于排版改动，不碰数字和术语。
    if (original.trim() == replacement.trim()) return false;
    if (replacement.isNotEmpty) {
      final before = _numberUnits(original);
      final after = _numberUnits(replacement);
      if (before.length != after.length) return true;
      for (var i = 0; i < before.length; i++) {
        if (before[i].digits != after[i].digits) return true;
        if (before[i].terminator != after[i].terminator) return true;
      }
    }
    if (!_startsAfterNumber(source, start)) return false;
    // 片段起点紧跟在数字后，因此它的首字符就是那个数字的术语。删掉或替换
    // 它都会破坏术语。
    if (original.isEmpty) return false;
    final first = _firstGrapheme(original);
    if (first.isEmpty || !_isTermCharacter(first.runes.first)) return false;
    if (replacement.isEmpty) return true;
    return first != _firstGrapheme(replacement);
  }

  /// 把 [text] 拆成其中包含的数字，以及每个数字后面紧跟的单个非空白字符。
  static List<_NumberUnit> _numberUnits(String text) {
    final units = <_NumberUnit>[];
    var index = 0;
    while (index < text.length) {
      if (!_isDigitUnit(text.codeUnitAt(index))) {
        index++;
        continue;
      }
      final start = index;
      while (index < text.length && _isDigitUnit(text.codeUnitAt(index))) {
        index++;
      }
      final digits = _normalizeDigits(text.substring(start, index));
      var next = index;
      while (next < text.length && _isBlankUnit(text.codeUnitAt(next))) {
        next++;
      }
      // 只用来分隔两个数字的字符不保护任何内容；数字周围的标点属于排版
      // 格式而非术语。
      var terminator = '';
      if (next < text.length) {
        final rune = _runeAt(text, next);
        if (_isTermCharacter(rune)) terminator = String.fromCharCode(rune);
      }
      units.add(_NumberUnit(digits, terminator));
    }
    return units;
  }

  /// 当片段起点紧跟在原文中的数字之后时返回 true。
  static bool _startsAfterNumber(String source, int start) {
    var index = start - 1;
    while (index >= 0 && _isBlankUnit(source.codeUnitAt(index))) {
      index--;
    }
    if (index < 0) return false;
    return _isDigitUnit(source.codeUnitAt(index));
  }

  /// 长句只改少量内容时返回 true。
  ///
  /// 比较前后公共前缀与后缀，只有中间真正变化的部分足够短才算局部校对；
  /// 整句改写、大段替换不会因此放行。
  static bool _isLocalLongEdit(
    String original,
    String replacement,
    int covered,
  ) {
    if (covered > kAiEditMaxLocalCoveredChars) return false;
    final before = original.characters.toList(growable: false);
    final after = replacement.characters.toList(growable: false);
    if ((before.length - after.length).abs() >
        kAiEditMaxLocalChangedChars * 2) {
      return false;
    }
    final maxPrefix = before.length < after.length
        ? before.length
        : after.length;
    var prefix = 0;
    while (prefix < maxPrefix && before[prefix] == after[prefix]) {
      prefix++;
    }
    final maxSuffix = maxPrefix - prefix;
    var suffix = 0;
    while (suffix < maxSuffix &&
        before[before.length - 1 - suffix] ==
            after[after.length - 1 - suffix]) {
      suffix++;
    }
    final changedBefore = covered - prefix - suffix;
    final changedAfter = after.length - prefix - suffix;
    if (changedBefore <= kAiEditMaxLocalChangedChars &&
        changedAfter <= kAiEditMaxLocalChangedChars) {
      return true;
    }
    // 长句里相隔较远的两处小改动：按最长公共子序列对齐后最多允许两段
    // 变化块，每段各自仍受局部改动上限约束；三处以上或大段改写不放行。
    final beforeMiddle = before.sublist(prefix, before.length - suffix);
    final afterMiddle = after.sublist(prefix, after.length - suffix);
    return _hasAtMostTwoLocalChanges(beforeMiddle, afterMiddle);
  }

  /// 按最长公共子序列对齐，统计变化块数量与每块改动的字符数。
  static bool _hasAtMostTwoLocalChanges(
    List<String> before,
    List<String> after,
  ) {
    final rows = before.length + 1;
    final cols = after.length + 1;
    final lcs = List.generate(
      rows,
      (_) => List<int>.filled(cols, 0),
      growable: false,
    );
    for (var i = 1; i < rows; i++) {
      for (var j = 1; j < cols; j++) {
        lcs[i][j] = before[i - 1] == after[j - 1]
            ? lcs[i - 1][j - 1] + 1
            : (lcs[i - 1][j] >= lcs[i][j - 1] ? lcs[i - 1][j] : lcs[i][j - 1]);
      }
    }
    var i = before.length;
    var j = after.length;
    var blocks = 0;
    var inBlock = false;
    var deleted = 0;
    var inserted = 0;
    while (i > 0 || j > 0) {
      if (i > 0 && j > 0 && before[i - 1] == after[j - 1]) {
        if (inBlock) {
          inBlock = false;
          deleted = 0;
          inserted = 0;
        }
        i--;
        j--;
        continue;
      }
      final takeDelete = i > 0 && (j == 0 || lcs[i - 1][j] >= lcs[i][j - 1]);
      if (!inBlock) {
        blocks++;
        if (blocks > 2) return false;
        inBlock = true;
        deleted = 0;
        inserted = 0;
      }
      if (takeDelete) {
        deleted++;
        if (deleted > kAiEditMaxLocalChangedChars) return false;
        i--;
      } else {
        inserted++;
        if (inserted > kAiEditMaxLocalChangedChars) return false;
        j--;
      }
    }
    return true;
  }

  /// 当修改改动范围过大、已不算局部纠错时返回 true。
  ///
  /// 校对修改应保持局部：可以覆盖一小段原文来定位问题，但不能把一段话换成
  /// 更长的内容。那就成改写了，行为提示词禁止这样做，读者也无法接受。
  static bool _editTooLarge(String original, String replacement) {
    final covered = original.characters.length;
    final produced = replacement.characters.length;
    if (produced == 0) {
      // 纯删除不受覆盖上限约束：删掉整句重复需要带上足够长的上下文来唯一
      // 定位，而删除本来就不是「改写成更长的句子」。但删得太多仍然是
      // 越界，所以留一个更高的上限。
      return covered > kAiEditMaxDeletedChars;
    }
    if (covered > kAiEditMaxCoveredChars &&
        !_isLocalLongEdit(original, replacement, covered)) {
      return true;
    }
    if (covered < kAiEditMinRatioLength) {
      if (produced - covered > kAiEditSmallMaxAddedChars) return true;
    } else if (produced - covered > kAiEditMaxAddedChars) {
      return true;
    }
    if (covered >= kAiEditMinRatioLength &&
        produced > covered * kAiEditMaxExpansionRatio) {
      return true;
    }
    return false;
  }

  /// 修改后引号或括号不配对的段落。
  ///
  /// 配对按整章判断：跨段延续的对白是合法的，逐段判断会误报。比较基准是
  /// 修改前的正文，因此原文本身就不配对时不算模型的错。
  ///
  /// 比较的是「整章扫描后仍未配上的符号集合」，不是缺口总数：跨段补齐一个
  /// 闭引号会把总数从 1 降到 0，是修好了；把缺口从一段搬到另一段则总数
  /// 不变，但原来那段没修好、新的一段又多了一个，仍然算变差。
  List<_BrokenPairs> _brokenQuotePairs(
    AiChapterSnapshot snapshot,
    List<String> composed,
    List<_Located> locations,
  ) {
    final before = _unmatchedPairSymbols(snapshot.paragraphs);
    final after = _unmatchedPairSymbols(composed);
    final introduced = _introducedPairSymbols(before, after);
    if (introduced.isEmpty) return const [];
    final affected = {for (final pair in introduced) pair.paragraphIndex};

    // 缺口可能在开引号所在段，实际删除闭引号的编辑却在另一段。
    // 在全章找会改变相应符号配对的编辑，跳过错字修正和自成对的引语。
    final types = {for (final pair in introduced) pair.pairIndex};
    final candidates = [
      for (final location in locations)
        if (types.any(
          (type) =>
              _pairEffect(location.edit.original, type) !=
              _pairEffect(location.edit.replacement, type),
        ))
          location,
    ];
    final indices = <int>{};
    for (final candidate in candidates.take(kAiQuoteAttributionMaxTrials)) {
      final trial = _composeEdits(snapshot, [
        for (final location in locations)
          if (location.editIndex != candidate.editIndex) location,
      ]);
      final remaining = _introducedPairSymbols(
        before,
        _unmatchedPairSymbols(trial.paragraphs),
      );
      // 多处错误可以独立出现。只要撤销后消除了部分新增缺口、且没有
      // 引入或转移其他缺口，就能确认责任。剔除后仍会再次校验整章。
      if (remaining.length < introduced.length &&
          _introducedPairSymbols(introduced, remaining).isEmpty) {
        indices.add(candidate.editIndex);
      }
    }
    if (indices.isEmpty) {
      // 多条编辑共同改变配对、单独撤销无法改善时，仍只退回相关候选。
      indices.addAll(candidates.map((candidate) => candidate.editIndex));
    }
    final implicated = {
      for (final location in locations)
        if (affected.contains(location.paragraphIndex)) location.paragraphIndex,
    };
    return [
      _BrokenPairs(
        text: implicated.isEmpty
            ? '全章的引号或括号没有配对'
            : '第${(implicated.toList()..sort()).map((index) => index + 1).join('、')}段的引号或括号没有配对',
        editIndices: List.unmodifiable(indices),
      ),
    ];
  }

  /// 整章扫描后仍未配上的引号与括号。
  ///
  /// 跨段对白是合法的：上一段以开头引号收尾、下一段再以同一个符号收尾，
  /// 整章一起扫描才算配上。因此这里按整章维护栈，缺口记在它所在的段落上。
  static List<_UnmatchedPair> _unmatchedPairSymbols(List<String> paragraphs) {
    final pairCount = kAiPunctuationPairs.length;
    final stacks = List.generate(pairCount, (_) => <(int, int)>[]);
    final unmatched = <_UnmatchedPair>[];
    for (var paragraph = 0; paragraph < paragraphs.length; paragraph++) {
      final text = paragraphs[paragraph];
      for (var offset = 0; offset < text.length; offset++) {
        final role = _pairRoles[text.codeUnitAt(offset)];
        if (role == null) continue;
        final pair = role > 0 ? role - 1 : -role - 1;
        if (role > 0) {
          stacks[pair].add((paragraph, offset));
          continue;
        }
        if (stacks[pair].isNotEmpty) {
          stacks[pair].removeLast();
          continue;
        }
        unmatched.add(
          _UnmatchedPair(
            pairIndex: pair,
            isOpen: false,
            paragraphIndex: paragraph,
            offset: offset,
          ),
        );
      }
    }
    for (var pair = 0; pair < pairCount; pair++) {
      for (final entry in stacks[pair]) {
        unmatched.add(
          _UnmatchedPair(
            pairIndex: pair,
            isOpen: true,
            paragraphIndex: entry.$1,
            offset: entry.$2,
          ),
        );
      }
    }
    unmatched.sort((a, b) {
      final byParagraph = a.paragraphIndex.compareTo(b.paragraphIndex);
      if (byParagraph != 0) return byParagraph;
      return a.offset.compareTo(b.offset);
    });
    return unmatched;
  }

  /// 修改后新出现的缺口：修改前就有、修改后仍原样存在的那些不算。
  static List<_UnmatchedPair> _introducedPairSymbols(
    List<_UnmatchedPair> before,
    List<_UnmatchedPair> after,
  ) {
    final remaining = <String, int>{};
    for (final pair in before) {
      final key = pair.signature;
      remaining[key] = (remaining[key] ?? 0) + 1;
    }
    final introduced = <_UnmatchedPair>[];
    for (final pair in after) {
      final key = pair.signature;
      final count = remaining[key] ?? 0;
      if (count > 0) {
        remaining[key] = count - 1;
        continue;
      }
      introduced.add(pair);
    }
    return introduced;
  }

  /// 成对符号码元到角色的映射：正数是左半边，负数是右半边，绝对值减一是
  /// 对子下标。一次扫描就能同时维护所有对子。
  static final Map<int, int> _pairRoles = () {
    final roles = <int, int>{};
    for (var i = 0; i < kAiPunctuationPairs.length; i++) {
      roles[kAiPunctuationPairs[i][0].codeUnitAt(0)] = i + 1;
      roles[kAiPunctuationPairs[i][1].codeUnitAt(0)] = -(i + 1);
    }
    return roles;
  }();

  // 抵消片段内已经配对的符号后，只剩需要从前文匹配的闭符号、
  // 留给后文匹配的开符号。两者分别计数，才能识别左右顺序颠倒。
  static (int, int) _pairEffect(String text, int pairIndex) {
    final role = pairIndex + 1;
    var closes = 0;
    var opens = 0;
    for (final unit in text.codeUnits) {
      final current = _pairRoles[unit];
      if (current == role) {
        opens++;
      } else if (current == -role) {
        if (opens > 0) {
          opens--;
        } else {
          closes++;
        }
      }
    }
    return (closes, opens);
  }

  /// 屏蔽词还原会根据上下文补全被遮蔽的字符，因此允许改动紧跟在数字后的
  /// 字符。
  ///
  /// 只有「输出自称屏蔽词还原」「原文里真有可见的掩码痕迹」且「替换结果
  /// 确实去掉了掩码」才豁免。`category` 是模型自由文本，单独看它可以被提示
  /// 注入（例如读者评论段）绕开护栏；要求掩码被移除，避免对含星号片段做
  /// 任意大幅改写时借用这个类别。
  static bool _isCensoredRecovery(
    String category,
    String original,
    String replacement,
  ) =>
      category.contains('屏蔽') &&
      _hasMaskedPlaceholder(original) &&
      !_hasMaskedPlaceholder(replacement);

  static bool _hasMaskedPlaceholder(String original) {
    if (original.isEmpty) return false;
    return original.contains('*') ||
        original.contains('＊') ||
        original.contains('□') ||
        original.contains('■') ||
        original.contains('口口') ||
        original.contains('XX') ||
        original.contains('\uFFFD');
  }

  static String _firstGrapheme(String text) {
    if (text.isEmpty) return '';
    return text.characters.first;
  }

  /// 全角数字与半角数字表示相同的数值，因此按数值比较，不算改动数字。
  static String _normalizeDigits(String digits) {
    final buffer = StringBuffer();
    for (final unit in digits.codeUnits) {
      if (unit >= 0xFF10 && unit <= 0xFF19) {
        buffer.writeCharCode(unit - 0xFF10 + 0x30);
      } else {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString();
  }

  static bool _isDigitUnit(int unit) =>
      (unit >= 0x30 && unit <= 0x39) || (unit >= 0xFF10 && unit <= 0xFF19);

  /// 字母和 CJK 字符可以充当紧跟数字的术语；数字周围的标点和符号不提供
  /// 任何保护。
  static bool _isTermCharacter(int rune) {
    if (rune >= 0x3400 && rune <= 0x4DBF) return true; // CJK extension A
    if (rune >= 0x4E00 && rune <= 0x9FFF) return true; // CJK unified
    if (rune >= 0xF900 && rune <= 0xFAFF) return true; // CJK compatibility
    if (rune >= 0x3040 && rune <= 0x30FF) return true; // kana
    if (rune >= 0xAC00 && rune <= 0xD7A3) return true; // hangul
    // 补充平面才看完整码点：0x10000-0x1FFFF 包含大量 emoji，不能因为
    // 高位代理就当成汉字；CJK 扩展区从 0x20000 起。
    if (rune >= 0x20000 && rune <= 0x323AF) return true; // supplementary CJK
    if (rune >= 0x41 && rune <= 0x5A) return true; // A-Z
    if (rune >= 0x61 && rune <= 0x7A) return true; // a-z
    if (rune >= 0xC0 && rune <= 0x24F) return true; // latin extended
    if (rune >= 0xFF21 && rune <= 0xFF3A) return true; // full width A-Z
    if (rune >= 0xFF41 && rune <= 0xFF5A) return true; // full width a-z
    return false;
  }

  /// 取 [index] 处完整码点（代理对合成一个 rune），越界返回 -1。
  static int _runeAt(String text, int index) {
    if (index < 0 || index >= text.length) return -1;
    final unit = text.codeUnitAt(index);
    if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < text.length) {
      final low = text.codeUnitAt(index + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        return 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
      }
    }
    return unit;
  }

  static bool _isBlankUnit(int unit) =>
      unit == 0x20 ||
      unit == 0x09 ||
      unit == 0x0A ||
      unit == 0x0D ||
      unit == 0x00A0 ||
      unit == 0x3000;

  static Set<int> _graphemeBoundaryOffsets(String text) {
    final offsets = <int>{0, text.length};
    var cursor = 0;
    for (final character in text.characters) {
      cursor += character.length;
      offsets.add(cursor);
    }
    return offsets;
  }

  static bool _isWellFormedUtf16(String text) {
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (i + 1 >= text.length) return false;
        final next = text.codeUnitAt(i + 1);
        if (next < 0xDC00 || next > 0xDFFF) return false;
        i++;
      } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
        return false;
      }
    }
    return true;
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.map((key, value) => MapEntry('$key', value));
    return null;
  }
}

/// 截取前 40 个字素簇作为错误详情键，避免按 UTF-16 截断代理对（如 emoji）。
String _clipDetailKey(String value, [int maxChars = 40]) {
  final chars = value.characters;
  return chars.length > maxChars ? chars.take(maxChars).toString() : value;
}

/// 为校验失败构造修复轮消息。
///
/// 模型只能修复它理解的问题，因此消息会解释错误码的含义。
/// [kAiTermDigitMutatedCode] 比较特殊：这类修改本身就被禁止，模型必须放弃
/// 它而不是改写它。
String aiBuildRepairMessage(List<AiValidationIssue> errors) {
  final payload = jsonEncode({
    'code': 'OUTPUT_VALIDATION_FAILED',
    'errors': errors.map((e) => e.toJson()).toList(),
  });
  final guarded = errors.any((e) => e.code == kAiTermDigitMutatedCode);
  final repeated = errors.any((e) => e.code == kAiRepeatCreatedCode);
  final redundant = errors.any((e) => e.code == kAiRedundantCreatedCode);
  final unbalanced = errors.any((e) => e.code == kAiQuoteUnbalancedCode);
  final tooLarge = errors.any((e) => e.code == kAiEditTooLargeCode);
  final buffer = StringBuffer()
    ..writeln('请重新生成完整 JSON 对象和完整 edits 数组，保留正确项并修复全部错误。');
  if (guarded || repeated || redundant) {
    // 这几类错误要靠「放弃造成问题的修改」来解决，删掉错误项正是对的做法。
    buffer.writeln('不要输出解释。');
  } else {
    buffer.writeln('不要把错误项删掉后只返回剩余项；不要输出解释。');
  }
  buffer
    ..write(payload)
    ..write(
      '\n重复 original 必须扩大包含未改上下文的片段；replacement 同时保留对应未改上下文；'
      '所有项不得重叠，且 original 必须完整落在一个段落内。',
    );
  if (guarded) {
    buffer.write(
      '\n错误码 $kAiTermDigitMutatedCode 表示该修改动了数字本身，'
      '或动了紧跟在数字后面的术语、量词或单位字。'
      '数字和紧跟数字的那个字必须原样保留；请放弃这些修改项，不要提交它们，'
      '只提交其它确实有问题的修改。',
    );
  }
  if (repeated) {
    buffer.write(
      '\n错误码 $kAiRepeatCreatedCode 表示你的修改让正文里出现了一句新的重复句'
      '（重复的那句在 detailKey 里）。'
      '请把造成重复的那句改成不重复的写法；如果只是原句本来就重复、'
      '你没有制造新的重复，就不要动它。'
      '不要通过删掉正文里其它正确的修改来规避。',
    );
  }
  if (redundant) {
    buffer.write(
      '\n错误码 $kAiRedundantCreatedCode 表示你的修改让相邻两句变成了几乎一样的重复表达'
      '（那句在 detailKey 里）。'
      '请把后一句改成真正不同的说法；如果原文本来就啰嗦、你没有制造新的啰嗦，'
      '就不要动它。'
      '不要通过删掉正文里其它正确的修改来规避。',
    );
  }
  if (unbalanced) {
    buffer.write(
      '\n错误码 $kAiQuoteUnbalancedCode 表示套用你的修改之后，正文里的引号或括号没有配对了'
      '（位置在 detailKey 里）。'
      '请把那处补上缺掉的另一半，或删掉多出来的另一半，让修改后的正文引号括号仍然成对。',
    );
  }
  if (tooLarge) {
    buffer.write(
      '\n错误码 $kAiEditTooLargeCode 表示这条修改改得太多了：'
      '要么它覆盖的原文太长，要么 replacement 比 original 长出太多。'
      '校对只改错的地方，不要改写或扩写句子；'
      '请把 original 缩到能唯一定位该处的最短片段，并让 replacement 只包含真正改动的部分。',
    );
  }
  return buffer.toString();
}

/// 重新校验 [edits] 并剔除未通过结构护栏的修改。
///
/// 缓存的正式结果不能因为一条修改触发护栏就丢掉其它全部修正，因此只剔除
/// 出问题的修改并重新校验剩余项。受护栏保护的错误码包括：数字/术语被改、
/// 新制造的重复、新制造的啰嗦重复句、引号括号不配对、改动幅度过大。其它
/// 失败保持原有行为。被剔除的修改会追加到 [droppedOut]，让展示层可以告诉
/// 用户有修改被丢弃，而不是悄悄减少数量。
(List<AiRawEdit>, AiValidationResult) aiRevalidateWithoutGuardedEdits(
  List<AiRawEdit> edits,
  AiValidationResult validation,
  AiChapterSnapshot snapshot, {
  AiValidator validator = const AiValidator(),
  List<AiRawEdit>? droppedOut,
}) {
  var current = List<AiRawEdit>.from(edits);
  var result = validation;
  bool isGuarded(String code) =>
      code == kAiTermDigitMutatedCode ||
      code == kAiRepeatCreatedCode ||
      code == kAiRedundantCreatedCode ||
      code == kAiQuoteUnbalancedCode ||
      code == kAiEditTooLargeCode;
  while (!result.valid) {
    final rejected = <int>{};
    for (final issue in result.errors) {
      if (!isGuarded(issue.code)) continue;
      final index = issue.editIndex;
      if (index != null) rejected.add(index);
      rejected.addAll(issue.editIndices);
    }
    if (rejected.isEmpty) {
      // 护栏错误没指明具体编辑（旧数据里的空 editIndices）：逐条试删找出
      // 能通过校验的方案；都不行就弃掉最后一条继续收敛，最多退到空编辑，
      // 而不是整章回退原文。混合了非护栏错误时仍按原样交给上层。
      if (!result.errors.every((issue) => isGuarded(issue.code))) break;
      if (current.isEmpty) break;
      var cleaned = false;
      for (var candidate = current.length - 1; candidate >= 0; candidate--) {
        final trial = <AiRawEdit>[
          for (var i = 0; i < current.length; i++)
            if (i != candidate) current[i],
        ];
        final trialResult = validator.validateContent(
          jsonEncode({'edits': trial.map((e) => e.toJson()).toList()}),
          snapshot,
        );
        if (!trialResult.valid) continue;
        droppedOut?.add(current[candidate]);
        current = trial;
        result = trialResult;
        cleaned = true;
        break;
      }
      if (cleaned) continue;
      final last = current.length - 1;
      droppedOut?.add(current[last]);
      current = current.sublist(0, last);
      result = validator.validateContent(
        jsonEncode({'edits': current.map((e) => e.toJson()).toList()}),
        snapshot,
      );
      continue;
    }
    final next = <AiRawEdit>[
      for (var i = 0; i < current.length; i++)
        if (!rejected.contains(i)) current[i],
    ];
    if (next.length == current.length) break;
    if (droppedOut != null) {
      for (var i = 0; i < current.length; i++) {
        if (rejected.contains(i)) droppedOut.add(current[i]);
      }
    }
    current = next;
    result = validator.validateContent(
      jsonEncode({'edits': current.map((e) => e.toJson()).toList()}),
      snapshot,
    );
  }
  return (current, result);
}

/// 整章扫描后仍未配上的一个引号或括号。
class _UnmatchedPair {
  const _UnmatchedPair({
    required this.pairIndex,
    required this.isOpen,
    required this.paragraphIndex,
    required this.offset,
  });

  /// 属于哪一对符号（对应 `kAiPunctuationPairs` 的下标）。
  final int pairIndex;

  /// 剩下的是左半边（等不到右半边）还是右半边（找不到左半边）。
  final bool isOpen;

  /// 缺口所在的段落下标。
  final int paragraphIndex;

  /// 缺口在段落内的偏移。
  final int offset;

  /// 缺口的位置特征：同一对符号、同样的左右、在同一段里就算同一个缺口。
  ///
  /// 段内偏移不参与比较：模型在同一段里把引号前面的文字改掉，缺口位置会
  /// 平移，但那不是「把缺口搬到别处」。
  String get signature =>
      '$pairIndex:${isOpen ? 'open' : 'close'}:$paragraphIndex';
}

/// 归因时最多试删多少条候选修改。
///
/// 试删复核要重新合成整章正文并重扫一遍配对，候选太多时开销会明显上升；
/// 超过这个数量就按「无法区分」处理，把候选一起记上。
const int kAiQuoteAttributionMaxTrials = 8;

/// 修改破坏引号或括号配对的位置。
class _BrokenPairs {
  const _BrokenPairs({required this.text, required this.editIndices});

  final String text;
  final List<int> editIndices;
}

/// 修改制造出的重复句。
class _NewDuplicate {
  const _NewDuplicate({
    required this.text,
    required this.normalized,
    required this.paragraphIndex,
    required this.editIndices,
  });

  final String text;
  final String normalized;
  final int paragraphIndex;
  final List<int> editIndices;
}

/// 一个数字以及紧跟其后的单个非空白字符。
class _NumberUnit {
  const _NumberUnit(this.digits, this.terminator);

  final String digits;
  final String terminator;
}

class _Located {
  const _Located({
    required this.editIndex,
    required this.start,
    required this.end,
    required this.paragraphIndex,
    required this.blockIndex,
    required this.edit,
  });

  final int editIndex;
  final int start;
  final int end;
  final int paragraphIndex;
  final int blockIndex;
  final AiRawEdit edit;
}
