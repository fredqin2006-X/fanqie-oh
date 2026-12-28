import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_prompt.dart';
import 'package:fqapp/services/ai_reading/ai_punctuation.dart';

void main() {
  group('标点与符号检测', () {
    test('中文里的半角标点会被报出来', () {
      final paragraph = '他推开门,屋里静得可怕。';
      final report = analyzeAiPunctuation([paragraph]);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiPunctuationKind.halfWidthPunctuation);
      expect(issue.paragraphIndex, 0);
      expect(paragraph.substring(issue.start, issue.end), ',');
      expect(issue.detail, contains('半角标点'));
    });

    test('数字和英文旁边的半角标点不算问题', () {
      final report = analyzeAiPunctuation(['他在3楼，看见了OK, thanks。']);
      expect(report.isEmpty, isTrue);
    });

    test('重复的标点会被报出来', () {
      final report = analyzeAiPunctuation(['他愣住了。。']);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.kind, AiPunctuationKind.repeatedPunctuation);
    });

    test('连续多个相同标点合并成一条问题', () {
      const paragraph = '他愣住了！！！';
      final report = analyzeAiPunctuation([paragraph]);
      final repeated = report.issues
          .where((issue) => issue.kind == AiPunctuationKind.repeatedPunctuation)
          .toList();
      expect(repeated, hasLength(1));
      final issue = repeated.single;
      expect(issue.start, paragraph.indexOf('！！！'));
      expect(issue.end, issue.start + 3);
      expect(issue.text, '！！！');
    });

    test('省略号和破折号连着出现不算重复', () {
      final report = analyzeAiPunctuation(['他想了想……然后走了——没有人拦他。']);
      expect(report.isEmpty, isTrue);
    });

    test('嵌套闭合符号不算标点重复', () {
      final report = analyzeAiPunctuation(['他补充（外层（内层））。']);
      expect(
        report.issues.where(
          (issue) => issue.kind == AiPunctuationKind.repeatedPunctuation,
        ),
        isEmpty,
      );
    });

    test('英文省略号不算标点重复', () {
      final report = analyzeAiPunctuation(['他说...然后走了。']);
      expect(
        report.issues.where(
          (issue) => issue.kind == AiPunctuationKind.repeatedPunctuation,
        ),
        isEmpty,
      );
    });

    test('引号没有配对会被报出来', () {
      final report = analyzeAiPunctuation(['他说：“走吧。']);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiPunctuationKind.unbalancedPair);
      expect(issue.detail, contains('没有配对'));
    });

    test('括号没有配对会被报出来', () {
      final report = analyzeAiPunctuation(['他補充了一句（这是注释。']);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.kind, AiPunctuationKind.unbalancedPair);
    });

    test('汉字之间的半角空格会被报出来', () {
      final paragraph = '他推开门 屋里静得可怕。';
      final report = analyzeAiPunctuation([paragraph]);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiPunctuationKind.halfWidthSpace);
      expect(issue.searchText, contains('他推开门'));
    });

    test('汉字之间连续多个半角空格会合并报成一条', () {
      const paragraph = '你好  世界，又   见面了。';
      final report = analyzeAiPunctuation([paragraph]);
      final spaces = report.issues
          .where((issue) => issue.kind == AiPunctuationKind.halfWidthSpace)
          .toList();
      expect(spaces, hasLength(2));
      expect(spaces[0].text, '  ');
      expect(paragraph.substring(spaces[0].start, spaces[0].end), '  ');
      expect(spaces[1].text, '   ');
      expect(paragraph.substring(spaces[1].start, spaces[1].end), '   ');
    });

    test('英文单词之间的空格保留，不报问题', () {
      final report = analyzeAiPunctuation(['Hello world, this is fine.']);
      expect(report.isEmpty, isTrue);
    });

    test('汉字与中文标点之间的半角空格也会被报出来', () {
      final paragraph = '你好 ，世界。';
      final report = analyzeAiPunctuation([paragraph]);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiPunctuationKind.halfWidthSpace);
      expect(issue.detail, contains('汉字或中文标点'));
      expect(issue.searchText, contains('你好'));
    });

    test('数字旁边的空格不算问题', () {
      final report = analyzeAiPunctuation(['他在 3 楼等他。']);
      expect(report.isEmpty, isTrue);
    });

    test('扩展区汉字旁的半角标点也会被报出来', () {
      final report = analyzeAiPunctuation(['𠮷,𠮷']);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.kind, AiPunctuationKind.halfWidthPunctuation);
    });

    test('扩展区汉字之间的半角空格也会被报出来', () {
      final report = analyzeAiPunctuation(['𠮷 𠮷']);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.kind, AiPunctuationKind.halfWidthSpace);
    });

    test('问题两侧的 emoji 都不会被上下文截断', () {
      final left = '${'😀' * 8}他 说。';
      final leftIssue = analyzeAiPunctuation([left]).issues.singleWhere(
        (item) => item.kind == AiPunctuationKind.halfWidthSpace,
      );
      expect(leftIssue.context, '😀😀😀😀他 说。');
      expect(leftIssue.searchText, leftIssue.context);

      final right = '他 说。啊${'😀' * 5}';
      final rightIssue = analyzeAiPunctuation([right]).issues.singleWhere(
        (item) => item.kind == AiPunctuationKind.halfWidthSpace,
      );
      expect(rightIssue.context, '他 说。啊😀😀😀');
    });

    test('段号与偏移都对得上', () {
      final paragraphs = ['第一段没有问题。', '第二段,有问题。'];
      final report = analyzeAiPunctuation(paragraphs);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.paragraphIndex, 1);
      expect(report.issues.single.start, 3);
    });
  });

  group('提示词线索', () {
    test('线索里写清段号与问题', () {
      final report = analyzeAiPunctuation(['第一段没有问题。', '第二段,有问题。']);
      final lines = aiPunctuationHintLines(report);
      expect(lines, hasLength(1));
      expect(lines.single, contains('第2段'));
      expect(lines.single, contains('半角标点'));
    });

    test('提示词说明覆盖汉字与中文标点之间的空格', () {
      expect(kAiPunctuationCheckPrompt, contains('汉字或中文标点之间夹着的半角空格'));
    });

    test('没有问题时没有线索', () {
      expect(
        aiPunctuationHintLines(const AiPunctuationReport.empty()),
        isEmpty,
      );
    });

    test('线索按字素截断，不切断代理对', () {
      const report = AiPunctuationReport([
        AiPunctuationIssue(
          kind: AiPunctuationKind.repeatedPunctuation,
          paragraphIndex: 0,
          start: 0,
          end: 8,
          text: '😀😀😀😀',
          detail: '标点重复了',
          context: '',
        ),
      ]);
      final lines = aiPunctuationHintLines(report, maxExcerpt: 3);
      expect(lines.single, contains('…😀😀😀'));
    });
  });

  group('引号括号配对统计', () {
    test('配对正确时没有缺口', () {
      expect(aiPairBalance('他说：“走吧。”').total, 0);
      expect(aiPairBalance('他补充（这是注释）。').total, 0);
    });

    test('缺一半算一个缺口', () {
      expect(aiPairBalance('他说：“走吧。').total, 1);
      expect(aiPairBalance('他说：走吧。”').total, 1);
    });

    test('左右写反了也算没配上', () {
      expect(aiPairBalance('他说：”走吧“').total, 2);
    });
  });

  group('跨段对白', () {
    test('跨段对白全章配平，不报引号不配对', () {
      final report = analyzeAiPunctuation(['“你来了。', '“我来了。”']);
      expect(
        report.issues.where(
          (issue) => issue.kind == AiPunctuationKind.unbalancedPair,
        ),
        isEmpty,
      );
    });

    test('连续两段以左括号开头不会被当成跨段对白豁免', () {
      final report = analyzeAiPunctuation(['（第一段没闭合。', '（第二段也没闭合。']);
      expect(
        report.issues.where(
          (issue) =>
              issue.kind == AiPunctuationKind.unbalancedPair &&
              issue.text.contains('（'),
        ),
        isNotEmpty,
      );
    });

    test('全章确实缺右引号时仍然报', () {
      final report = analyzeAiPunctuation(['“你来了。', '“我来了。']);
      expect(
        report.issues.where(
          (issue) => issue.kind == AiPunctuationKind.unbalancedPair,
        ),
        isNotEmpty,
      );
    });
  });
}
