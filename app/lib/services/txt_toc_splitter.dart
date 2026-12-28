import 'dart:async';
import 'dart:isolate';

import '../models/txt_toc_rule.dart';
import 'txt_text_pipeline.dart';

/// Pure chapter slice produced by [TxtTocSplitter].
class SplitTxtChapter {
  const SplitTxtChapter({
    required this.title,
    required this.text,
    this.volumeName = '',
  });

  final String title;
  final String text;
  final String volumeName;
}

class TxtSplitOutcome {
  const TxtSplitOutcome({
    required this.chapters,
    this.ruleId,
    this.ruleName,
    this.rulePattern,
  });

  final List<SplitTxtChapter> chapters;
  final String? ruleId;
  final String? ruleName;
  final String? rulePattern;
}

final _leadingFlags = RegExp(r'^\(\?([imsu]+)\)');
final _volumeLinePattern = RegExp(
  r'^[ \t\u3000]*(?:第?[0-9０-９零〇一二三四五六七八九十百千万两]+[卷部集])(?:\s+.*)?$',
);

/// Compiles a Legado-style TXT TOC regex into a Dart [RegExp], translating
/// leading inline flags `(?i)/(?m)/(?s)/(?u)` and Java horizontal-space `\h`.
RegExp compileTxtTocPattern(String raw) {
  var source = raw.trim();
  if (source.isEmpty) throw const FormatException('目录正则不能为空');
  var caseSensitive = true;
  var multiLine = false;
  var dotAll = false;
  final match = _leadingFlags.firstMatch(source);
  if (match != null) {
    final flags = match.group(1)!;
    if (flags.contains('i')) caseSensitive = false;
    if (flags.contains('m')) multiLine = true;
    if (flags.contains('s')) dotAll = true;
    source = source.substring(match.end);
  }
  // Translate Java `\h` horizontal whitespace to Dart character class.
  source = source.replaceAll(r'\h', r'[ \t\u00A0\u3000]');
  if (source.isEmpty) throw const FormatException('目录正则不能为空');
  return RegExp(
    source,
    unicode: true,
    caseSensitive: caseSensitive,
    multiLine: multiLine,
    dotAll: dotAll,
  );
}

String normalizeTxtSource(String source) => sanitizeTxtForImport(source);

/// Synchronous pure TXT chapter splitter. Used inside worker isolates and unit
/// tests.
TxtSplitOutcome splitTxtChaptersSync(
  String source, {
  TxtTocRule? explicitRule,
  String? customPattern,
  List<TxtTocRule> enabledRules = TxtTocRule.builtInRules,
  int maxChapters = 20000,
}) {
  final normalized = normalizeTxtSource(source);
  if (normalized.isEmpty) throw const FormatException('TXT 正文为空');
  final lines = normalized.split('\n');

  if (customPattern != null && customPattern.trim().isNotEmpty) {
    final compiled = compileTxtTocPattern(customPattern);
    final chapters = _splitWithPattern(
      lines,
      normalized,
      compiled,
      maxChapters: maxChapters,
    );
    return TxtSplitOutcome(
      chapters: chapters,
      ruleId: 'custom',
      ruleName: '自定义正则',
      rulePattern: customPattern.trim(),
    );
  }

  if (explicitRule != null) {
    final compiled = compileTxtTocPattern(explicitRule.rule);
    final chapters = _splitWithPattern(
      lines,
      normalized,
      compiled,
      maxChapters: maxChapters,
      detectVolumes: explicitRule.id == 'builtin_volume_chapter',
    );
    return TxtSplitOutcome(
      chapters: chapters,
      ruleId: explicitRule.id,
      ruleName: explicitRule.name,
      rulePattern: explicitRule.rule,
    );
  }

  // Auto mode: prefer legacy default rule when it cleanly splits multiple
  // chapters (preserving 100% compatibility with existing tests/imports);
  // otherwise pick the enabled rule that yields the most valid chapters.
  final active = [
    for (final r in enabledRules)
      if (r.enable) r,
  ];
  final candidates = active.isEmpty ? TxtTocRule.builtInRules : active;

  TxtSplitOutcome? best;
  for (final rule in candidates) {
    try {
      final compiled = compileTxtTocPattern(rule.rule);
      final chapters = _splitWithPattern(
        lines,
        normalized,
        compiled,
        maxChapters: maxChapters,
        detectVolumes: rule.id == 'builtin_volume_chapter',
      );
      if (rule.id == TxtTocRule.legacyDefaultId && chapters.length > 1) {
        return TxtSplitOutcome(
          chapters: chapters,
          ruleId: rule.id,
          ruleName: rule.name,
          rulePattern: rule.rule,
        );
      }
      if (best == null || chapters.length > best.chapters.length) {
        best = TxtSplitOutcome(
          chapters: chapters,
          ruleId: rule.id,
          ruleName: rule.name,
          rulePattern: rule.rule,
        );
      }
    } on FormatException catch (error) {
      // A title-only TXT has no readable body under the primary rule; never
      // let an unrelated rule swallow it as plain body text.
      if (rule.id == TxtTocRule.legacyDefaultId &&
          error.message == 'TXT 中没有可导入的正文') {
        rethrow;
      }
    } catch (_) {
      // Skip broken user rule during auto selection.
    }
  }
  if (best != null && best.chapters.isNotEmpty) return best;
  return TxtSplitOutcome(
    chapters: [SplitTxtChapter(title: '正文', text: normalized)],
    ruleId: TxtTocRule.autoRuleId,
    ruleName: '单章正文',
  );
}

List<SplitTxtChapter> _splitWithPattern(
  List<String> lines,
  String normalized,
  RegExp headingPattern, {
  required int maxChapters,
  bool detectVolumes = false,
}) {
  final headings = <int>[];
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index].trim();
    if (line.isNotEmpty &&
        line.length <= 100 &&
        headingPattern.hasMatch(line)) {
      headings.add(index);
    }
    if (headings.length > maxChapters) {
      throw const FormatException('章节数量超过支持上限');
    }
  }

  final chapters = <SplitTxtChapter>[];
  var currentVolume = '';
  if (headings.length > 1) {
    // Preserve non-empty preface text before the first chapter heading.
    if (headings.first > 0) {
      final preface = lines.sublist(0, headings.first).join('\n').trim();
      if (preface.isNotEmpty && preface != '前言') {
        chapters.add(SplitTxtChapter(title: '前言', text: preface));
      }
    }
    for (var index = 0; index < headings.length; index++) {
      final start = headings[index];
      final end = index + 1 < headings.length
          ? headings[index + 1]
          : lines.length;
      final content = lines.sublist(start, end).join('\n').trim();
      if (content.isEmpty) continue;
      final title = lines[start].trim();
      if (content == title) {
        if (detectVolumes && _volumeLinePattern.hasMatch(title)) {
          currentVolume = title;
        }
        continue;
      }
      chapters.add(
        SplitTxtChapter(title: title, text: content, volumeName: currentVolume),
      );
    }
  } else {
    final chapterTitle = headings.isEmpty ? '正文' : lines[headings.first].trim();
    if (normalized != chapterTitle) {
      chapters.add(SplitTxtChapter(title: chapterTitle, text: normalized));
    }
  }
  if (chapters.isEmpty) throw const FormatException('TXT 中没有可导入的正文');
  return chapters;
}

/// Timeout-protected Isolate wrapper so malicious or catastrophic user regexes
/// can never freeze the UI isolate.
class TxtTocSplitter {
  const TxtTocSplitter._();

  static const defaultTimeout = Duration(seconds: 3);

  static Future<void> validatePattern(
    String pattern, {
    Duration timeout = const Duration(seconds: 1),
  }) async {
    await _runInIsolate((
      mode: 'validate',
      source: '',
      rule: null,
      customPattern: pattern,
      enabledRules: const <TxtTocRule>[],
    ), timeout: timeout);
  }

  static Future<TxtSplitOutcome> splitInIsolate(
    String source, {
    TxtTocRule? explicitRule,
    String? customPattern,
    List<TxtTocRule> enabledRules = TxtTocRule.builtInRules,
    Duration timeout = defaultTimeout,
  }) async {
    final raw =
        await _runInIsolate((
              mode: 'split',
              source: source,
              rule: explicitRule,
              customPattern: customPattern,
              enabledRules: enabledRules,
            ), timeout: timeout)
            as TxtSplitOutcome;
    return raw;
  }

  static Future<Object?> _runInIsolate(
    ({
      String mode,
      String source,
      TxtTocRule? rule,
      String? customPattern,
      List<TxtTocRule> enabledRules,
    })
    request, {
    required Duration timeout,
  }) async {
    final port = ReceivePort();
    final completer = Completer<Object?>();
    completer.future.ignore();
    Isolate? worker;
    Timer? timer;
    void fail(Object error) {
      if (!completer.isCompleted) completer.completeError(error);
    }

    final sub = port.listen((message) {
      if (completer.isCompleted) return;
      if (message is Map && message['ready'] == true) {
        timer = Timer(timeout, () => fail(const FormatException('目录规则执行超时')));
      } else if (message is Map && message['error'] is String) {
        fail(FormatException(message['error'] as String));
      } else if (message is Map && message.containsKey('result')) {
        completer.complete(message['result']);
      } else {
        fail(const FormatException('目录切分任务异常退出'));
      }
    });
    try {
      worker = await Isolate.spawn(
        _workerMain,
        (port.sendPort, request),
        onError: port.sendPort,
        onExit: port.sendPort,
      );
      return await completer.future;
    } finally {
      timer?.cancel();
      worker?.kill(priority: Isolate.immediate);
      await sub.cancel();
      port.close();
    }
  }
}

void _workerMain(
  (
    SendPort,
    ({
      String mode,
      String source,
      TxtTocRule? rule,
      String? customPattern,
      List<TxtTocRule> enabledRules,
    }),
  )
  args,
) {
  final (port, req) = args;
  port.send({'ready': true});
  try {
    if (req.mode == 'validate') {
      final regex = compileTxtTocPattern(req.customPattern ?? '');
      // Probe against a short sample to catch runtime regex errors early.
      regex.hasMatch('第一章 测试标题');
      port.send({'result': null});
      return;
    }
    final outcome = splitTxtChaptersSync(
      req.source,
      explicitRule: req.rule,
      customPattern: req.customPattern,
      enabledRules: req.enabledRules,
    );
    port.send({'result': outcome});
  } catch (error) {
    port.send({
      'error': error is FormatException ? error.message : '目录正则无效：$error',
    });
  }
}
