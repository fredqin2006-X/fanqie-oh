import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_protocol.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

AiChapterSnapshot _snapshot(List<String> paragraphs) =>
    AiChapterSnapshotBuilder.fromContent(
      ChapterContent(
        blocks: [for (final text in paragraphs) ChapterParagraph(text)],
      ),
      '',
    );

String _edit(String original, String replacement, {String category = '标点'}) =>
    '{"edits":[{"original":"$original","replacement":"$replacement",'
    '"category":"$category","reason":"测试"}]}';

void main() {
  group('引号括号配对', () {
    test('修改掉了右引号会被挡下', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final result = const AiValidator().validateContent(
        _edit('走吧。”', '走吧。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiQuoteUnbalancedCode);
      expect(result.errors.single.editIndices, isNotEmpty);
    });

    test('多出来一个右引号会被挡下', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final result = const AiValidator().validateContent(
        _edit('。”', '。””'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiQuoteUnbalancedCode);
    });

    test('原文本来就没配对、模型没动就放行', () {
      final snapshot = _snapshot(['他说：“走吧。', '他快步走了。']);
      final result = const AiValidator().validateContent(
        _edit('他快步走了。', '他快步走远了。'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('跨段对话的引号能配上就放行', () {
      final snapshot = _snapshot(['“走吧。', '明天见。”']);
      final result = const AiValidator().validateContent(
        _edit('明天见。”', '明天见。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiQuoteUnbalancedCode);
    });

    test('成对换成另一种引号放行', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final result = const AiValidator().validateContent(
        _edit('“走吧。”', '「走吧。」'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('括号被拆散会被挡下', () {
      final snapshot = _snapshot(['他补充（这是注释）一句。']);
      final result = const AiValidator().validateContent(
        _edit('）', '））'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiQuoteUnbalancedCode);
    });

    test('普通修改不受影响', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final result = const AiValidator().validateContent(
        _edit('走吧', '快走'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('整章变差但逐段都看不出变差时只指向改动配对字符的编辑', () {
      final snapshot = _snapshot(['“走吧。', '明天见。”', '他推开门。']);
      final validation = const AiValidator().validateContent(
        '{"edits":['
        '{"original":"他推开门","replacement":"他推开了门",'
        '"category":"语病","reason":"测试"},'
        '{"original":"明天见。”","replacement":"明天见。",'
        '"category":"标点","reason":"测试"}'
        ']}',
        snapshot,
      );
      expect(validation.valid, isFalse);
      final issue = validation.errors.firstWhere(
        (e) => e.code == kAiQuoteUnbalancedCode,
      );
      expect(issue.detailKey, '全章的引号或括号没有配对');
      expect(issue.editIndices, [1]);
    });

    test('一修一坏但缺口总数不变也会被挡下', () {
      final snapshot = _snapshot(['“甲””乙']);
      final validation = const AiValidator().validateContent(
        _edit('”乙', '乙“'),
        snapshot,
      );
      expect(validation.valid, isFalse);
      final issue = validation.errors.firstWhere(
        (e) => e.code == kAiQuoteUnbalancedCode,
      );
      expect(issue.editIndices, contains(0));
      expect(issue.detailKey, contains('第1段'));
    });

    test('把缺口从上一段搬到下一段同样会被挡下', () {
      final snapshot = _snapshot(['“甲””乙', '“丙丁”']);
      final validation = const AiValidator().validateContent(
        '{"edits":['
        '{"original":"”乙","replacement":"乙",'
        '"category":"标点","reason":"测试"},'
        '{"original":"丙丁”","replacement":"丙丁",'
        '"category":"标点","reason":"测试"}'
        ']}',
        snapshot,
      );
      expect(validation.valid, isFalse);
      final issue = validation.errors.firstWhere(
        (e) => e.code == kAiQuoteUnbalancedCode,
      );
      expect(issue.detailKey, contains('第2段'));
      expect(issue.editIndices, contains(1));
    });
  });

  test('跨段补齐右引号后放行', () {
    // 原文的开口引号在第一段，模型在第二段补上闭引号：整章配对后不再有
    // 缺口，属于修好了，不该再触发一次修复轮。
    final snapshot = _snapshot(['他说：“走吧。', '明天见。']);
    final result = const AiValidator().validateContent(
      _edit('明天见。', '明天见。”'),
      snapshot,
    );
    expect(result.valid, isTrue);
  });

  test('跨段对话被删掉闭引号仍会被挡下', () {
    final snapshot = _snapshot(['他说：“走吧。”', '明天见。']);
    final result = const AiValidator().validateContent(
      _edit('走吧。”', '走吧。'),
      snapshot,
    );
    expect(result.valid, isFalse);
    expect(result.errors.single.code, kAiQuoteUnbalancedCode);
  });

  test('把缺口从一段搬到另一段仍会被挡下', () {
    final snapshot = _snapshot(['他说：“走吧。', '明天见。']);
    final validation = const AiValidator().validateContent(
      '{"edits":['
      '{"original":"他说：“走吧。","replacement":"他说：走吧。",'
      '"category":"标点","reason":"测试"},'
      '{"original":"明天见。","replacement":"明天见。“",'
      '"category":"标点","reason":"测试"}'
      ']}',
      snapshot,
    );
    expect(validation.valid, isFalse);
    final issue = validation.errors.firstWhere(
      (e) => e.code == kAiQuoteUnbalancedCode,
    );
    expect(issue.detailKey, contains('第2段'));
  });

  group('整章配对归因', () {
    void check(
      List<String> paragraphs,
      List<(String, String)> changes,
      List<int> rejected,
    ) {
      final snapshot = _snapshot(paragraphs);
      final edits = [
        for (final (original, replacement) in changes)
          AiRawEdit(
            original: original,
            replacement: replacement,
            category: '标点',
            reason: '测试',
          ),
      ];
      final validation = const AiValidator().validateContent(
        jsonEncode({'edits': edits.map((edit) => edit.toJson()).toList()}),
        snapshot,
      );
      final issue = validation.errors.singleWhere(
        (e) => e.code == kAiQuoteUnbalancedCode,
      );
      expect(issue.editIndices, unorderedEquals(rejected));
      final dropped = <AiRawEdit>[];
      final (kept, result) = aiRevalidateWithoutGuardedEdits(
        edits,
        validation,
        snapshot,
        droppedOut: dropped,
      );
      expect(result.valid, isTrue);
      expect(dropped, unorderedEquals(rejected.map((i) => edits[i])));
      expect(kept, [
        for (var i = 0; i < edits.length; i++)
          if (!rejected.contains(i)) edits[i],
      ]);
    }

    test('闭引号被删，开引号所在段的错别字修复保留', () {
      check(['他推开们，说：“走吧。', '明天见。”'], [('推开们', '推开门'), ('明天见。”', '明天见。')], [1]);
    });

    test('两种引号分别受损，保留独立的括号修复', () {
      check(
        ['他（愣了一下，说：“走吧。”她说：「好。」'],
        [('愣了一下', '愣了一下）'), ('走吧。”', '走吧。'), ('好。」', '好。')],
        [1, 2],
      );
    });

    test('同类引号的多个缺口不连带删除配平的引语', () {
      check(
        ['他问：“去哪？”她答：“回家。”有人说再见。'],
        [('去哪？”', '去哪？'), ('回家。”', '回家。'), ('说再见。', '说“再见。”')],
        [0, 1],
      );
    });

    test('交换引号顺序也能归因，不丢掉同段纠错', () {
      check(['他推开们，说：“走吧。”'], [('推开们', '推开门'), ('“走吧。”', '”走吧。“')], [1]);
    });
  });

  test('同段里的引号错误不会连带丢掉前面那条正确修改', () {
    final snapshot = _snapshot(['他推开们，说：“走吧。”']);
    final validation = const AiValidator().validateContent(
      '{"edits":['
      '{"original":"推开们","replacement":"推开门",'
      '"category":"错别字","reason":"测试"},'
      '{"original":"走吧。”","replacement":"走吧。",'
      '"category":"标点","reason":"测试"}'
      ']}',
      snapshot,
    );
    expect(validation.valid, isFalse);
    final issue = validation.errors.firstWhere(
      (e) => e.code == kAiQuoteUnbalancedCode,
    );
    // 只指认破坏配对的那一条，错字修正不该被算成肇事者。
    expect(issue.editIndices, [1]);

    final (edits, result) = aiRevalidateWithoutGuardedEdits(
      const [
        AiRawEdit(
          original: '推开们',
          replacement: '推开门',
          category: '错别字',
          reason: '测试',
        ),
        AiRawEdit(
          original: '走吧。”',
          replacement: '走吧。',
          category: '标点',
          reason: '测试',
        ),
      ],
      validation,
      snapshot,
    );
    expect(result.valid, isTrue);
    expect(edits, hasLength(1));
    expect(edits.single.replacement, '推开门');
  });

  group('修复轮文案', () {
    test('配对被破坏要说明怎么改', () {
      final message = aiBuildRepairMessage([
        const AiValidationIssue(
          code: kAiQuoteUnbalancedCode,
          detailKey: '第1段的引号或括号没有配对',
        ),
      ]);
      expect(message, contains(kAiQuoteUnbalancedCode));
      expect(message, contains('没有配对'));
      expect(message, contains('成对'));
    });

    test('展示层会丢掉造成配对问题的修改', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final validation = const AiValidator().validateContent(
        _edit('走吧。”', '走吧。'),
        snapshot,
      );
      expect(validation.valid, isFalse);
      final (edits, result) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original: '走吧。”',
            replacement: '走吧。',
            category: '标点',
            reason: '测试',
          ),
        ],
        validation,
        snapshot,
      );
      expect(edits, isEmpty);
      expect(result.valid, isTrue);
    });
  });

  group('配对统计与编辑 json', () {
    test('错误里带上出错的段落', () {
      final snapshot = _snapshot(['他说：“走吧。”']);
      final validation = const AiValidator().validateContent(
        jsonEncode({
          'edits': [
            {
              'original': '走吧。”',
              'replacement': '走吧。',
              'category': '标点',
              'reason': '测试',
            },
          ],
        }),
        snapshot,
      );
      expect(validation.errors.single.detailKey, contains('第1段'));
    });
  });
}
