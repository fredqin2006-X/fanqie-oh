import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import '../models/text_replacement_rule.dart';
import 'chapter_text_formatter.dart';

enum TextBoundaryBias { start, end }

class TextReplacementCancellation {
  bool _cancelled = false;
  void Function()? _onCancel;
  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    _onCancel?.call();
  }
}

class _Edit {
  const _Edit(this.start, this.end, this.outputStart, this.outputEnd);
  final int start, end, outputStart, outputEnd;
}

class _MapStage {
  _MapStage(this.edits);
  final List<_Edit> edits;

  int map(int offset, TextBoundaryBias bias, {required bool reverse}) {
    var delta = 0;
    for (final edit in edits) {
      final a = reverse ? edit.outputStart : edit.start;
      final b = reverse ? edit.outputEnd : edit.end;
      final c = reverse ? edit.start : edit.outputStart;
      final d = reverse ? edit.end : edit.outputEnd;
      if (offset < a) return offset + delta;
      if (offset == a) return a == b && bias == TextBoundaryBias.end ? d : c;
      if (offset < b) return bias == TextBoundaryBias.start ? c : d;
      if (offset == b) return d;
      delta = d - b;
    }
    return offset + delta;
  }
}

/// Coordinates are UTF-16 offsets, matching Flutter TextPosition.
class TextOffsetMap {
  TextOffsetMap(this.sourceLength, this.displayLength, this._stages);
  final int sourceLength, displayLength;
  final List<_MapStage> _stages;

  factory TextOffsetMap.identity(int length) =>
      TextOffsetMap(length, length, const []);

  /// Builds one mapping stage from source/display replacement segments.
  factory TextOffsetMap.fromSegments(
    int sourceLength,
    int displayLength,
    List<({int start, int end, int outputStart, int outputEnd})> segments,
  ) {
    final edits = [
      for (final segment in segments)
        _Edit(
          segment.start,
          segment.end,
          segment.outputStart,
          segment.outputEnd,
        ),
    ]..sort((a, b) => a.start.compareTo(b.start));
    return TextOffsetMap(
      sourceLength,
      displayLength,
      edits.isEmpty ? const [] : [_MapStage(edits)],
    );
  }

  /// Composes this map with [next], where [next] maps this map's display
  /// coordinates into its own display coordinates.
  TextOffsetMap followedBy(TextOffsetMap next) {
    if (_stages.isEmpty) return next;
    if (next._stages.isEmpty) return this;
    return TextOffsetMap(sourceLength, next.displayLength, [
      ..._stages,
      ...next._stages,
    ]);
  }

  int toSource(int displayOffset, {required TextBoundaryBias bias}) {
    var value = displayOffset.clamp(0, displayLength);
    for (final stage in _stages.reversed) {
      value = stage.map(value, bias, reverse: true);
    }
    return value.clamp(0, sourceLength);
  }

  int toDisplay(int sourceOffset, {required TextBoundaryBias bias}) {
    var value = sourceOffset.clamp(0, sourceLength);
    for (final stage in _stages) {
      value = stage.map(value, bias, reverse: false);
    }
    return value.clamp(0, displayLength);
  }
}

class TextReplacementResult {
  TextReplacementResult({
    required this.source,
    required this.content,
    required this.snapshotRevision,
    this.paragraphMaps = const {},
    this.displayTitle,
    this.titleMap,
    this.error,
  });
  final ChapterContent source;
  final ChapterContent content;
  final int snapshotRevision;
  final Map<int, TextOffsetMap> paragraphMaps;
  final String? displayTitle;
  final TextOffsetMap? titleMap;
  final String? error;

  List<ChapterBlock> bodyBlocks(String title) {
    final indices = {
      for (var i = 0; i < source.blocks.length; i++) source.blocks[i]: i,
    };
    return [
      for (final block in source.withoutLeadingTitle(title).blocks)
        content.blocks[indices[block]!],
    ];
  }

  bool bodyIsEmpty(String title) {
    final body = source.withoutLeadingTitle(title);
    return body.blocks.isNotEmpty &&
        body.blocks.every((block) {
          if (block is! ChapterParagraph) return false;
          final i = source.blocks.indexOf(block);
          return (content.blocks[i] as ChapterParagraph).text.trim().isEmpty;
        });
  }
}

class TextReplacementEngine {
  TextReplacementEngine({this.timeout = const Duration(seconds: 1)})
    : _customTimeout = timeout != const Duration(seconds: 1);
  static final instance = TextReplacementEngine();
  final Duration timeout;
  final bool _customTimeout;
  final _cache = <String, TextReplacementResult>{};

  Future<void> validateRule(TextReplacementRule rule) => validateRules([rule]);

  Future<void> validateRules(List<TextReplacementRule> rules) async {
    final ids = <String>{};
    for (final rule in rules) {
      rule.validateStructure();
      if (!ids.add(rule.id)) throw const FormatException('规则标识重复');
    }
    if (!rules.any((rule) => rule.isRegex)) return;
    final budget = _validationBudget(rules);
    await _run(null, '', rules, const [], null, budget);
  }

  Duration _validationBudget(List<TextReplacementRule> rules) {
    if (_customTimeout) return timeout;
    final scaledMs = math.max(
      timeout.inMilliseconds,
      (rules.length * 15).clamp(1000, 15000),
    );
    return Duration(milliseconds: scaledMs);
  }

  Duration _transformBudget(List<TextReplacementRule> rules) {
    if (_customTimeout) return timeout;
    if (rules.isEmpty) return timeout;
    var maxRuleMs = timeout.inMilliseconds;
    for (final r in rules) {
      if (r.timeoutMillisecond > maxRuleMs) maxRuleMs = r.timeoutMillisecond;
    }
    return Duration(milliseconds: maxRuleMs.clamp(1000, 30000));
  }

  static int _rulesFingerprint(
    List<TextReplacementRule> bodyRules,
    List<TextReplacementRule> titleRules,
  ) {
    var hash = Object.hash(bodyRules.length, titleRules.length);
    for (final r in bodyRules) {
      hash = Object.hash(
        hash,
        r.id,
        r.pattern,
        r.replacement,
        r.isRegex,
        r.crossParagraph,
        r.timeoutMillisecond,
      );
    }
    hash = Object.hash(hash, 0x55aa55aa);
    for (final r in titleRules) {
      hash = Object.hash(
        hash,
        r.id,
        r.pattern,
        r.replacement,
        r.isRegex,
        r.timeoutMillisecond,
      );
    }
    return hash;
  }

  Future<TextReplacementResult> transform({
    required ChapterContent source,
    required String chapterTitle,
    required TextReplacementSnapshot snapshot,
    TextReplacementCancellation? cancellation,
    TextReplacementContext? context,
    TextReplacementTarget target = TextReplacementTarget.content,
    bool includeTitle = true,
  }) async {
    TextReplacementResult original([String? error]) => TextReplacementResult(
      source: source,
      content: source,
      snapshotRevision: snapshot.revision,
      error: error,
    );
    if (!snapshot.active || cancellation?.cancelled == true) return original();

    final bodyRules = snapshot.matchingRules(target: target, context: context);
    final titleRules =
        includeTitle &&
            target == TextReplacementTarget.content &&
            chapterTitle.isNotEmpty
        ? snapshot.matchingRules(
            target: TextReplacementTarget.title,
            context: context,
          )
        : const <TextReplacementRule>[];
    if (bodyRules.isEmpty && titleRules.isEmpty) return original();

    final matchedFingerprint = _rulesFingerprint(bodyRules, titleRules);
    final sourceText = source.toCacheText();
    final key =
        '${sourceText.hashCode}:${sourceText.length}:$chapterTitle:'
        '${snapshot.revision}:$matchedFingerprint';
    final cached = _cache.remove(key);
    if (cached != null && cached.source.toCacheText() == sourceText) {
      _cache[key] = cached;
      if (identical(cached.source, source)) return cached;
      return TextReplacementResult(
        source: source,
        content: cached.content,
        snapshotRevision: cached.snapshotRevision,
        paragraphMaps: cached.paragraphMaps,
        displayTitle: cached.displayTitle,
        titleMap: cached.titleMap,
        error: cached.error,
      );
    }
    TextReplacementResult result;
    try {
      final budget = _transformBudget([...bodyRules, ...titleRules]);
      final workerResult =
          await _run(
                source,
                chapterTitle,
                bodyRules,
                titleRules,
                cancellation,
                budget,
              )
              as _WorkerOutput;
      if (cancellation?.cancelled == true) return original();
      final changes = workerResult.changes;
      result = TextReplacementResult(
        source: source,
        snapshotRevision: snapshot.revision,
        paragraphMaps: Map.unmodifiable(
          changes.map((i, v) => MapEntry(i, v.$2)),
        ),
        displayTitle: workerResult.displayTitle,
        titleMap: workerResult.titleMap,
        content: ChapterContent(
          blocks: [
            for (var i = 0; i < source.blocks.length; i++)
              if (changes[i] case final change?)
                ChapterParagraph(
                  change.$1,
                  paraIndex: (source.blocks[i] as ChapterParagraph).paraIndex,
                  startMs: (source.blocks[i] as ChapterParagraph).startMs,
                  isImageCaption:
                      (source.blocks[i] as ChapterParagraph).isImageCaption,
                )
              else
                source.blocks[i],
          ],
          legacyText: source.legacyText,
          illustrationsChecked: source.illustrationsChecked,
          paragraphIdsChecked: source.paragraphIdsChecked,
          timelineChecked: source.timelineChecked,
          blockTypesChecked: source.blockTypesChecked,
        ),
      );
    } catch (error) {
      if (cancellation?.cancelled == true) return original();
      result = original(error is FormatException ? error.message : '$error');
    }
    _cache[key] = result;
    while (_cache.length > 8) {
      _cache.remove(_cache.keys.first);
    }
    return result;
  }

  Future<Object?> _run(
    ChapterContent? source,
    String title,
    List<TextReplacementRule> bodyRules,
    List<TextReplacementRule> titleRules,
    TextReplacementCancellation? cancellation,
    Duration budget,
  ) async {
    final port = ReceivePort();
    final done = Completer<Object?>();
    // Cancellation can precede Isolate.spawn completing. Register an error
    // listener immediately; awaiting below still receives the same error.
    done.future.ignore();
    Isolate? worker;
    Timer? timer;
    void fail(Object error) {
      if (!done.isCompleted) done.completeError(error);
    }

    final subscription = port.listen((message) {
      if (done.isCompleted) return;
      if (message is Map && message['ready'] == true) {
        timer = Timer(budget, () => fail(const FormatException('替换规则执行超时')));
      } else if (message is Map && message['error'] is String) {
        fail(FormatException(message['error'] as String));
      } else if (message is Map && message.containsKey('result')) {
        done.complete(message['result']);
      } else {
        fail(const FormatException('替换任务异常退出'));
      }
    });
    cancellation?._onCancel = () => fail(const FormatException('替换任务已取消'));
    try {
      worker = await Isolate.spawn(
        _replacementWorker,
        (port.sendPort, source, title, bodyRules, titleRules),
        onError: port.sendPort,
        onExit: port.sendPort,
      );
      if (cancellation?.cancelled == true) {
        fail(const FormatException('替换任务已取消'));
      }
      return await done.future;
    } finally {
      timer?.cancel();
      cancellation?._onCancel = null;
      worker?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      port.close();
    }
  }
}

class _WorkerOutput {
  const _WorkerOutput({
    required this.changes,
    this.displayTitle,
    this.titleMap,
  });

  final Map<int, (String, TextOffsetMap)> changes;
  final String? displayTitle;
  final TextOffsetMap? titleMap;
}

final _leadingFlags = RegExp(r'^\(\?([imsu]+)\)');

RegExp? _compile(TextReplacementRule rule) {
  rule.validateStructure();
  if (!rule.isRegex) return null;
  var source = rule.pattern;
  var caseSensitive = true;
  var multiLine = false;
  var dotAll = false;
  final flagMatch = _leadingFlags.firstMatch(source);
  if (flagMatch != null) {
    final flags = flagMatch.group(1)!;
    if (flags.contains('i')) caseSensitive = false;
    if (flags.contains('m')) multiLine = true;
    if (flags.contains('s')) dotAll = true;
    source = source.substring(flagMatch.end);
    if (source.isEmpty) {
      throw const FormatException('匹配内容不能为空');
    }
  }
  final regex = RegExp(
    source,
    unicode: true,
    caseSensitive: caseSensitive,
    multiLine: multiLine,
    dotAll: dotAll,
  );
  // A non-capturing empty alternative exposes groupCount even if the actual
  // pattern cannot match the empty validation sample. It does not renumber groups.
  final groups = RegExp(
    '(?:$source)|',
    unicode: true,
    caseSensitive: caseSensitive,
    multiLine: multiLine,
    dotAll: dotAll,
  ).firstMatch('')!.groupCount;
  _expandTemplate(rule.replacement, groups, (_) => '');
  return regex;
}

String _expandTemplate(
  String template,
  int groups,
  String Function(int) group, {
  int? maxLength,
}) {
  final out = StringBuffer();
  void append(String value) {
    if (maxLength != null && out.length + value.length > maxLength) {
      throw const FormatException('替换结果超过大小限制');
    }
    out.write(value);
  }

  for (var i = 0; i < template.length; i++) {
    final ch = template[i];
    if (ch != r'$') {
      append(ch);
      continue;
    }
    if (++i >= template.length) throw const FormatException(r'美元符请写为 $$');
    if (template[i] == r'$') {
      append(r'$');
      continue;
    }
    final digit = int.tryParse(template[i]);
    if (digit == null) throw const FormatException(r'替换模板仅支持 $0…$99 和 $$');
    var number = digit;
    final next = i + 1 < template.length ? int.tryParse(template[i + 1]) : null;
    if (next != null) {
      number = number * 10 + next;
      i++;
    }
    if (number > groups) throw const FormatException('替换模板引用了不存在的捕获组');
    append(group(number));
  }
  return out.toString();
}

final _lineBreakPattern = RegExp(r'[\r\n\u0085\u2028\u2029]');

({String text, _MapStage? stage, int editsCount}) _applyOneRuleToText({
  required String text,
  required TextReplacementRule rule,
  required RegExp? regex,
  required bool allowLineBreaks,
  required int remainingBudget,
  required int editCount,
}) {
  final matches = regex?.allMatches(text) ?? rule.pattern.allMatches(text);
  final buffer = StringBuffer();
  final edits = <_Edit>[];
  var cursor = 0;
  var currentEdits = editCount;
  for (final match in matches) {
    final maxOut =
        remainingBudget +
        text.length -
        (buffer.length + match.start - cursor + text.length - match.end);
    final replacement = regex == null
        ? rule.replacement
        : _expandTemplate(
            rule.replacement,
            match.groupCount,
            (i) => match.group(i) ?? '',
            maxLength: maxOut < 0 ? 0 : maxOut,
          );
    if (!allowLineBreaks && _lineBreakPattern.hasMatch(replacement)) {
      throw const FormatException('替换结果不能包含换行');
    }
    final projectedGrowth =
        (buffer.length +
            (match.start - cursor) +
            replacement.length +
            (text.length - match.end)) -
        text.length;
    if (projectedGrowth > remainingBudget || ++currentEdits > 200000) {
      throw const FormatException('替换结果超过大小限制');
    }
    buffer.write(text.substring(cursor, match.start));
    final start = buffer.length;
    buffer.write(replacement);
    edits.add(_Edit(match.start, match.end, start, buffer.length));
    cursor = match.end;
  }
  if (edits.isEmpty) {
    return (text: text, stage: null, editsCount: currentEdits);
  }
  buffer.write(text.substring(cursor));
  return (
    text: buffer.toString(),
    stage: _MapStage(edits),
    editsCount: currentEdits,
  );
}

/// Applies rules sequentially to a single-line string (paragraph or title).
({String text, List<_MapStage> stages, int editCount}) _applySingleLine({
  required String initial,
  required List<(TextReplacementRule, RegExp?)> compiled,
  required int limit,
  required int chapterLength,
  required int editCount,
}) {
  var text = initial;
  var totalLength = chapterLength;
  var edits = editCount;
  final stages = <_MapStage>[];
  for (final (rule, regex) in compiled) {
    if (!rule.enabled) continue;
    final res = _applyOneRuleToText(
      text: text,
      rule: rule,
      regex: regex,
      allowLineBreaks: false,
      remainingBudget: limit - totalLength,
      editCount: edits,
    );
    edits = res.editsCount;
    if (res.stage != null) {
      totalLength += res.text.length - text.length;
      text = res.text;
      stages.add(res.stage!);
    }
  }
  return (text: text, stages: stages, editCount: edits);
}

/// Applies mixed single-paragraph and cross-paragraph rules across a contiguous
/// prose run, then projects output back onto the original paragraph slots so
/// block count, paragraph metadata (`paraIndex`/`startMs`), and bounded per-slot
/// offset maps stay valid for every downstream consumer (including EPUB).
({Map<int, (String, TextOffsetMap)> changes, int chapterLength, int editCount})
_applyProseRunCrossParagraph({
  required List<int> indices,
  required List<String> originals,
  required List<(TextReplacementRule, RegExp?)> compiled,
  required int limit,
  required int chapterLength,
  required int editCount,
}) {
  final slotStarts = <int>[];
  final slotEnds = <int>[];
  var cursor = 0;
  for (var k = 0; k < originals.length; k++) {
    slotStarts.add(cursor);
    cursor += originals[k].length;
    slotEnds.add(cursor);
    if (k + 1 < originals.length) cursor += 1; // '\n'
  }
  final originalJoined = originals.join('\n');
  var joined = originalJoined;
  var totalLength = chapterLength;
  var edits = editCount;
  final runStages = <_MapStage>[];

  for (final (rule, regex) in compiled) {
    if (!rule.enabled) continue;
    if (rule.crossParagraph) {
      final res = _applyOneRuleToText(
        text: joined,
        rule: rule,
        regex: regex,
        allowLineBreaks: true,
        remainingBudget: limit - totalLength,
        editCount: edits,
      );
      edits = res.editsCount;
      if (res.stage != null) {
        totalLength += res.text.length - joined.length;
        joined = res.text;
        runStages.add(res.stage!);
      }
    } else {
      // Apply non-cross-paragraph rule line-by-line so it never eats '\n'.
      final lines = joined.split('\n');
      final outBuf = StringBuffer();
      final stageEdits = <_Edit>[];
      var inLineOffset = 0;
      for (var li = 0; li < lines.length; li++) {
        if (li > 0) {
          outBuf.write('\n');
          inLineOffset += 1;
        }
        final line = lines[li];
        final lineOutStart = outBuf.length;
        final res = _applyOneRuleToText(
          text: line,
          rule: rule,
          regex: regex,
          allowLineBreaks: false,
          remainingBudget: limit - totalLength,
          editCount: edits,
        );
        edits = res.editsCount;
        if (res.stage != null) {
          totalLength += res.text.length - line.length;
          for (final e in res.stage!.edits) {
            stageEdits.add(
              _Edit(
                inLineOffset + e.start,
                inLineOffset + e.end,
                lineOutStart + e.outputStart,
                lineOutStart + e.outputEnd,
              ),
            );
          }
          outBuf.write(res.text);
        } else {
          outBuf.write(line);
        }
        inLineOffset += line.length;
      }
      if (stageEdits.isNotEmpty) {
        joined = outBuf.toString();
        runStages.add(_MapStage(stageEdits));
      }
    }
  }

  if (runStages.isEmpty) {
    return (changes: const {}, chapterLength: totalLength, editCount: edits);
  }

  final runMap = TextOffsetMap(originalJoined.length, joined.length, runStages);

  int slotForSourceOffset(int sourceOffset) {
    for (var k = 0; k < originals.length; k++) {
      if (sourceOffset <= slotEnds[k]) return k;
    }
    return originals.length - 1;
  }

  // Group output lines back into their originating source paragraph slots.
  final slotParts = List.generate(originals.length, (_) => <String>[]);
  final slotDisplayStarts = List<int?>.filled(originals.length, null);
  var segCursor = 0;
  final segments = joined.split('\n');
  for (var s = 0; s < segments.length; s++) {
    final seg = segments[s];
    final segStart = segCursor;
    segCursor += seg.length + 1;
    if (seg.isEmpty) continue;
    final srcPos = runMap.toSource(segStart, bias: TextBoundaryBias.end);
    final slot = slotForSourceOffset(srcPos);
    slotParts[slot].add(seg);
    slotDisplayStarts[slot] ??= segStart;
  }

  final changes = <int, (String, TextOffsetMap)>{};
  for (var k = 0; k < originals.length; k++) {
    final orig = originals[k];
    final nextText = slotParts[k].join('\n');
    if (nextText == orig) continue;
    final blockIndex = indices[k];
    final segs = <({int start, int end, int outputStart, int outputEnd})>[];
    if (orig.isNotEmpty || nextText.isNotEmpty) {
      segs.add((
        start: 0,
        end: orig.length,
        outputStart: 0,
        outputEnd: nextText.length,
      ));
    }
    changes[blockIndex] = (
      nextText,
      TextOffsetMap.fromSegments(orig.length, nextText.length, segs),
    );
  }
  return (changes: changes, chapterLength: totalLength, editCount: edits);
}

void _replacementWorker(
  (
    SendPort,
    ChapterContent?,
    String,
    List<TextReplacementRule>,
    List<TextReplacementRule>,
  )
  args,
) {
  final (port, source, title, bodyRules, titleRules) = args;
  port.send({'ready': true});
  try {
    final compiledBody = [for (final rule in bodyRules) (rule, _compile(rule))];
    final compiledTitle = [
      for (final rule in titleRules) (rule, _compile(rule)),
    ];
    if (source == null) {
      port.send({'result': null});
      return;
    }

    final body = source.withoutLeadingTitle(title).blocks.toSet();
    final originalLength = source.blocks
        .whereType<ChapterParagraph>()
        .fold<int>(0, (n, p) => n + p.text.length);
    final limit = math.max(65536, originalLength * 4);
    final changes = <int, (String, TextOffsetMap)>{};
    var chapterLength = originalLength;
    var editCount = 0;

    // Optional chapter title replacement (`scopeTitle == true`).
    String? displayTitle;
    TextOffsetMap? titleMap;
    if (title.isNotEmpty && compiledTitle.isNotEmpty) {
      final titleResult = _applySingleLine(
        initial: title,
        compiled: compiledTitle,
        limit: math.max(4096, title.length * 4),
        chapterLength: title.length,
        editCount: editCount,
      );
      editCount = titleResult.editCount;
      if (titleResult.stages.isNotEmpty) {
        displayTitle = titleResult.text;
        titleMap = TextOffsetMap(
          title.length,
          titleResult.text.length,
          titleResult.stages,
        );
      }
    }

    final hasCrossParagraph = bodyRules.any(
      (rule) => rule.enabled && rule.crossParagraph,
    );
    if (!hasCrossParagraph) {
      for (var index = 0; index < source.blocks.length; index++) {
        final block = source.blocks[index];
        if (block is! ChapterParagraph ||
            block.isImageCaption ||
            !body.contains(block)) {
          continue;
        }
        final res = _applySingleLine(
          initial: block.text,
          compiled: compiledBody,
          limit: limit,
          chapterLength: chapterLength,
          editCount: editCount,
        );
        editCount = res.editCount;
        if (res.stages.isNotEmpty) {
          chapterLength += res.text.length - block.text.length;
          changes[index] = (
            res.text,
            TextOffsetMap(block.text.length, res.text.length, res.stages),
          );
        }
      }
    } else {
      final runIndices = <int>[];
      final runTexts = <String>[];
      void flushRun() {
        if (runIndices.isEmpty) return;
        final res = _applyProseRunCrossParagraph(
          indices: runIndices,
          originals: runTexts,
          compiled: compiledBody,
          limit: limit,
          chapterLength: chapterLength,
          editCount: editCount,
        );
        chapterLength = res.chapterLength;
        editCount = res.editCount;
        changes.addAll(res.changes);
        runIndices.clear();
        runTexts.clear();
      }

      for (var index = 0; index < source.blocks.length; index++) {
        final block = source.blocks[index];
        if (block is ChapterParagraph &&
            !block.isImageCaption &&
            body.contains(block)) {
          runIndices.add(index);
          runTexts.add(block.text);
        } else {
          flushRun();
        }
      }
      flushRun();
    }

    port.send({
      'result': _WorkerOutput(
        changes: changes,
        displayTitle: displayTitle,
        titleMap: titleMap,
      ),
    });
  } catch (error) {
    port.send({
      'error': error is FormatException ? error.message : '替换规则无效：$error',
    });
  }
}
