import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_protocol.dart';
import 'package:fqapp/services/ai_reading/ai_text_quality.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

AiChapterSnapshot _snapshot(List<String> paragraphs) =>
    AiChapterSnapshotBuilder.fromContent(
      ChapterContent(
        blocks: [for (final text in paragraphs) ChapterParagraph(text)],
      ),
      '',
    );

String _edit(String original, String replacement, {String category = '重复表达'}) =>
    '{"edits":[{"original":"$original","replacement":"$replacement",'
    '"category":"$category","reason":"测试"}]}';

void main() {
  group('不得制造新的重复句', () {
    test('模型把另一句改成重复句会被挡下', () {
      final snapshot = _snapshot(['他经过三年的苦修终于升到了第十五级。', '他又升了一级。']);
      final result = const AiValidator().validateContent(
        _edit('他又升了一级。', '他经过三年的苦修终于升到了第十五级。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiRepeatCreatedCode);
      expect(result.errors.single.editIndices, isNotEmpty);
    });

    test('原文本来就重复、改完不再重复就放行', () {
      final snapshot = _snapshot([
        '他经过三年的苦修终于升到了第十五级。',
        '于是他经过三年的苦修终于升到了第十五级。',
      ]);
      final result = const AiValidator().validateContent(
        _edit('于是他经过三年的苦修终于升到了第十五级。', '于是他终于升到了第十五级。'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('普通修改不受影响', () {
      final snapshot = _snapshot(['他经过三年的苦修终于升到了第十五级。', '他又升了一级。']);
      final result = const AiValidator().validateContent(
        _edit('他又升了一级。', '他又升了一级半。'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });
  });

  group('不得制造新的啰嗦', () {
    test('模型把后一句改成前一句的近似复读会被挡下', () {
      final snapshot = _snapshot(['他经过三年的苦修终于升到了第十五级。他抬头看了看天色，已经不早了。']);
      final result = const AiValidator().validateContent(
        _edit('他抬头看了看天色，已经不早了。', '他经过三年的苦修终于升到了第十四级。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiRedundantCreatedCode);
      expect(result.errors.single.editIndices, isNotEmpty);
    });

    test('普通的改写不受影响', () {
      final snapshot = _snapshot(['他经过三年的苦修终于升到了第十五级。他抬头看了看天色，已经不早了。']);
      final result = const AiValidator().validateContent(
        _edit('他抬头看了看天色，已经不早了。', '他抬头看了看天色，天已经黑透了。'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('模型改前一句制造冗余也会被挡下', () {
      final snapshot = _snapshot(['他低头盯着脚下的石板，一句话也没说。他抬头看了看窗外的天色，心里很不安。']);
      final result = const AiValidator().validateContent(
        _edit('他低头盯着脚下的石板，一句话也没说。', '他抬头看了看窗外的天色，心里很慌张。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRedundantCreatedCode,
      );
      expect(issue.editIndices, [0]);
    });

    test('仅标点替换不误归因到冗余错误', () {
      final snapshot = _snapshot([
        '他低头盯着脚下的石板，一句话也没说。他抬头看了看窗外的天色，心里很不安。',
        '他推开门。',
      ]);
      final payload = jsonEncode({
        'edits': [
          {
            'original': '他低头盯着脚下的石板，一句话也没说。',
            'replacement': '他抬头看了看窗外的天色，心里很慌张。',
            'category': '重复表达',
            'reason': '测试',
          },
          {
            'original': '他推开门。',
            'replacement': '他推开门！',
            'category': '标点',
            'reason': '测试',
          },
        ],
      });
      final result = const AiValidator().validateContent(payload, snapshot);
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRedundantCreatedCode,
      );
      expect(issue.editIndices, [0]);
    });

    test('删除造成新冗余时错误仍指向具体编辑并可被剔除', () {
      final snapshot = _snapshot([
        '他抬头看了看窗外的天色，心里很不安。他慢慢走到窗前，抬头看了看窗外的天色，心里很焦躁。',
      ]);
      final result = const AiValidator().validateContent(
        _edit('他慢慢走到窗前，', ''),
        snapshot,
      );
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRedundantCreatedCode,
      );
      expect(issue.editIndices, contains(0));
      final dropped = <AiRawEdit>[];
      final (edits, revalidated) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original: '他慢慢走到窗前，',
            replacement: '',
            category: '重复表达',
            reason: '测试',
          ),
        ],
        result,
        snapshot,
        droppedOut: dropped,
      );
      expect(edits, isEmpty);
      expect(revalidated.valid, isTrue);
      expect(dropped, hasLength(1));
    });

    test('删除夹在两条既有冗余句之间的句子不算新造冗余', () {
      final snapshot = _snapshot([
        '他抬头看了看窗外的天色，心里很不安。他慢慢走到窗前。他抬头看了看窗外的天色，心里很焦躁。',
      ]);
      final result = const AiValidator().validateContent(
        _edit('他慢慢走到窗前。', ''),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('中间原句被替换而非纯删除时仍拦截新造冗余', () {
      final snapshot = _snapshot([
        '他抬头看了看窗外的天色，心里很不安。他慢慢走到窗前。他抬头看了看窗外的天色，心里很焦躁。',
      ]);
      final result = const AiValidator().validateContent(
        _edit('他慢慢走到窗前。', '，'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(
        result.errors.map((error) => error.code),
        contains(kAiRedundantCreatedCode),
      );
    });

    test('短替换不会把无关编辑一并归因到新造冗余', () {
      final snapshot = _snapshot([
        '他抬头看了看窗外的天色，心里很不安。他慢慢走到窗前，抬头看了看窗外的天色，心里很焦躁。',
        '她推开门。',
      ]);
      final payload = jsonEncode({
        'edits': [
          {
            'original': '她',
            'replacement': '他',
            'category': '错别字',
            'reason': '测试',
          },
          {
            'original': '他慢慢走到窗前，',
            'replacement': '',
            'category': '重复表达',
            'reason': '测试',
          },
        ],
      });
      final result = const AiValidator().validateContent(payload, snapshot);
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRedundantCreatedCode,
      );
      expect(issue.editIndices, [1]);
      final dropped = <AiRawEdit>[];
      final (edits, revalidated) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original: '她',
            replacement: '他',
            category: '错别字',
            reason: '测试',
          ),
          AiRawEdit(
            original: '他慢慢走到窗前，',
            replacement: '',
            category: '重复表达',
            reason: '测试',
          ),
        ],
        result,
        snapshot,
        droppedOut: dropped,
      );
      expect(revalidated.valid, isTrue);
      expect(edits.map((edit) => edit.original).toList(), ['她']);
      expect(dropped.map((edit) => edit.original).toList(), ['他慢慢走到窗前，']);
    });

    test('跨段兜底归因优先选择离问题段落最近的编辑', () {
      final snapshot = _snapshot([
        '他走进了那间昏暗的屋子，心里有些不安。',
        '夜深了，风从窗缝里钻进来。',
        '他慢慢地走进了那间昏暗的屋子，心里有些不安。',
        '她推开门。',
      ]);
      final payload = jsonEncode({
        'edits': [
          {
            'original': '她推开门。',
            'replacement': '他推开门。',
            'category': '错别字',
            'reason': '测试',
          },
          {
            'original': '慢慢地',
            'replacement': '',
            'category': '重复表达',
            'reason': '测试',
          },
        ],
      });
      final result = const AiValidator().validateContent(payload, snapshot);
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRepeatCreatedCode,
      );
      expect(issue.editIndices, [1]);
    });

    test('同段多条编辑时冗余归因只选离相关句子最近的一条', () {
      final snapshot = _snapshot([
        '他己经走出门。他抬头看了看窗外的天色，心里很不安。他慢慢走到窗前，抬头看了看窗外的天色，心里很焦躁。',
      ]);
      final payload = jsonEncode({
        'edits': [
          {
            'original': '己经',
            'replacement': '已经',
            'category': '错别字',
            'reason': '测试',
          },
          {
            'original': '他慢慢走到窗前，',
            'replacement': '',
            'category': '重复表达',
            'reason': '测试',
          },
        ],
      });
      final result = const AiValidator().validateContent(payload, snapshot);
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRedundantCreatedCode,
      );
      expect(issue.editIndices, [1]);
    });

    test('删除造成新重复句时错误仍指向具体编辑并可被剔除', () {
      final snapshot = _snapshot(['他慢慢地走到了城门口，停下脚步等待。他走到了城门口，停下脚步等待。']);
      final result = const AiValidator().validateContent(
        _edit('慢慢地', ''),
        snapshot,
      );
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRepeatCreatedCode,
      );
      expect(issue.editIndices, contains(0));
      final dropped = <AiRawEdit>[];
      final (edits, revalidated) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original: '慢慢地',
            replacement: '',
            category: '重复表达',
            reason: '测试',
          ),
        ],
        result,
        snapshot,
        droppedOut: dropped,
      );
      expect(edits, isEmpty);
      expect(revalidated.valid, isTrue);
      expect(dropped, hasLength(1));
    });

    test('短替换造成新重复句时错误仍指向具体编辑并可被剔除', () {
      final snapshot = _snapshot(['他慢慢地走到了城门口，停下脚步等待。他慢慢地走到了城门口，停下脚步等一等。']);
      final result = const AiValidator().validateContent(
        _edit('等一等', '等待'),
        snapshot,
      );
      expect(result.valid, isFalse);
      final issue = result.errors.firstWhere(
        (error) => error.code == kAiRepeatCreatedCode,
      );
      expect(issue.editIndices, contains(0));
      final dropped = <AiRawEdit>[];
      final (edits, revalidated) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original: '等一等',
            replacement: '等待',
            category: '重复表达',
            reason: '测试',
          ),
        ],
        result,
        snapshot,
        droppedOut: dropped,
      );
      expect(edits, isEmpty);
      expect(revalidated.valid, isTrue);
      expect(dropped, hasLength(1));
    });

    test('护栏错误没给编辑下标时逐条试删收敛而不是整章回退', () {
      final snapshot = _snapshot(['他推开门，屋里静得可怕。']);
      const edits = [
        AiRawEdit(
          original: '推开门',
          replacement: '推开木门',
          category: '语病',
          reason: '测试',
        ),
        AiRawEdit(
          original: '屋里静得可怕',
          replacement: '屋里安静得可怕',
          category: '语病',
          reason: '测试',
        ),
      ];
      final dropped = <AiRawEdit>[];
      final (kept, result) = aiRevalidateWithoutGuardedEdits(
        edits,
        AiValidationResult.failure(const [
          AiValidationIssue(code: kAiRepeatCreatedCode),
        ]),
        snapshot,
        droppedOut: dropped,
      );
      expect(result.valid, isTrue);
      expect(kept, hasLength(1));
      expect(kept.single.original, '推开门');
      expect(dropped, hasLength(1));
      expect(dropped.single.original, '屋里静得可怕');
    });

    test('原文本来就冗余、只修正其中一句错别字时放行', () {
      final snapshot = _snapshot(['他的眼中闪过一丝不易察觉的寒光。他的眼中闪过一丝不易察觉的冷意。']);
      final result = const AiValidator().validateContent(
        _edit('寒光', '寒芒', category: '错别字'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('原文本来就重复时不算模型新造', () {
      final snapshot = _snapshot(['他抬头看了看天色，已经不老了。他抬头看了看天色，已经不老了。']);
      final result = const AiValidator().validateContent(
        _edit('已经不老了。他抬头', '已经不老了！他抬头'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });
  });

  group('提示词行', () {
    test('列出重复位置与类型', () {
      final report = analyzeAiTextQuality([
        '经过不懈的努力a升到了15级。',
        '它终于经过不懈的努力a升到了15级。',
      ]);
      final lines = aiRepeatHintLines(report);
      expect(lines, hasLength(1));
      expect(lines.single, contains('【重复表达】'));
      expect(lines.single, contains('第2段'));
      expect(lines.single, contains('第1段'));
    });

    test('同段相邻句冗余不写成与同一段重复', () {
      final report = analyzeAiTextQuality([
        '他抬头看了看窗外的天色，心里很不安。他抬头看了看窗外的天色，心里很焦躁。',
      ]);
      final lines = aiRepeatHintLines(report);
      expect(lines, hasLength(1));
      expect(lines.single, contains('与同段前后句重复'));
      expect(lines.single, isNot(contains('第1段与第1段')));
    });

    test('没有重复时不给提示词行', () {
      expect(aiRepeatHintLines(analyzeAiTextQuality(['他推开门。'])), isEmpty);
    });
  });
}
