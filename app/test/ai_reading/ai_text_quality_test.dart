import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_text_quality.dart';
import 'package:fqapp/widgets/reader/reader_find_panel.dart';

void main() {
  group('重复', () {
    test('后一句把前一句的内容又说了一遍', () {
      final report = analyzeAiTextQuality([
        '经过不懈的努力a升到了15级。',
        '它终于经过不懈的努力a升到了15级。',
      ]);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiTextQualityKind.repeatedContent);
      expect(issue.paragraphIndex, 1);
      expect(issue.peerParagraphIndex, 0);
      expect(issue.text, '它终于经过不懈的努力a升到了15级');
      expect(issue.peerText, '经过不懈的努力a升到了15级');
      expect(issue.searchText, '经过不懈的努力a升到了15级');
    });

    test('同一句话在别的段落又出现了一次', () {
      final report = analyzeAiTextQuality([
        '他走进房间，看到了满地的血迹。',
        '屋子里静得可怕，只有水滴声。',
        '他走进房间，看到了满地的血迹。',
      ]);
      final duplicates = report.issues
          .where((issue) => issue.kind == AiTextQualityKind.duplicateSentence)
          .toList();
      expect(duplicates, hasLength(1));
      expect(duplicates.single.paragraphIndex, 2);
      expect(duplicates.single.peerParagraphIndex, 0);
    });

    test('标点和空白不同也算同一句', () {
      final report = analyzeAiTextQuality([
        '他走进房间，看到了满地的血迹。',
        '他走进房间 看到了满地的血迹！',
      ]);
      expect(
        report.issues
            .where((issue) => issue.kind == AiTextQualityKind.duplicateSentence)
            .length,
        1,
      );
    });

    test('全角数字按同一个数字算', () {
      final report = analyzeAiTextQuality([
        '他修炼了整整一天一夜，终于到了15级。',
        '他修炼了整整一天一夜，终于到了１５级。',
      ]);
      expect(
        report.issues
            .where((issue) => issue.kind == AiTextQualityKind.duplicateSentence)
            .length,
        1,
      );
    });

    test('上一章出现过的整句会被报出来', () {
      final report = analyzeAiTextQuality(
        ['他走进房间，看到了满地的血迹。', '屋子里静得可怕，只有水滴声。'],
        previousParagraphs: ['他走进房间，看到了满地的血迹。'],
      );
      final cross = report.issues.where((issue) => issue.crossChapter).toList();
      expect(cross, hasLength(1));
      expect(cross.single.paragraphIndex, 0);
      expect(cross.single.peerParagraphIndex, 0);
      expect(cross.single.peerText, '他走进房间，看到了满地的血迹');
    });

    test('跨章整句重复不会再报一条包含式重复', () {
      final report = analyzeAiTextQuality(
        ['他忽然觉得今天的事情不太对劲。'],
        previousParagraphs: ['他忽然觉得今天的事情不太对劲，可又说不上来哪里不对。', '他忽然觉得今天的事情不太对劲。'],
      );
      final cross = report.issues.where((issue) => issue.crossChapter).toList();
      expect(cross, hasLength(1));
      expect(cross.single.kind, AiTextQualityKind.duplicateSentence);
    });

    test('跨章重复只报告，不进提示词行', () {
      final report = analyzeAiTextQuality(
        ['他走进房间，看到了满地的血迹。'],
        previousParagraphs: ['他走进房间，看到了满地的血迹。'],
      );
      expect(report.issues.where((issue) => issue.crossChapter), hasLength(1));
      expect(aiRepeatHintLines(report), isEmpty);
    });

    test('没有上一章时不报跨章重复', () {
      final report = analyzeAiTextQuality(['他走进房间，看到了满地的血迹。']);
      expect(report.issues.where((issue) => issue.crossChapter), isEmpty);
    });

    test('数字不同就不是同一句', () {
      final report = analyzeAiTextQuality([
        '他修炼了整整一天一夜，终于到了15级。',
        '他修炼了整整一天一夜，终于到了16级。',
      ]);
      expect(report.issues, isEmpty);
    });

    test('小数与千分位不会被归一化成同一个数字', () {
      final report = analyzeAiTextQuality([
        '他修炼了整整一天一夜，终于到了1.5级。',
        '他修炼了整整一天一夜，终于到了15级。',
      ]);
      expect(report.issues, isEmpty);
      expect(
        normalizeForCompare('他花了1,000金币'),
        isNot(normalizeForCompare('他花了1000金币')),
      );
    });

    test('同一段里的重复不算问题', () {
      final report = analyzeAiTextQuality([
        '他终于决定离开这个让他讨厌的城市。他终于决定离开这个让他讨厌的城市。',
      ]);
      expect(report.issues, isEmpty);
    });

    test('同一段里的包含式重复也不算问题', () {
      final report = analyzeAiTextQuality([
        '他忽然觉得今天的事情不太对劲。他忽然觉得今天的事情不太对劲，可又说不上来哪里不对。',
      ]);
      expect(report.issues, isEmpty);
    });

    test('短对白重复不算问题', () {
      final report = analyzeAiTextQuality(['好。是。', '嗯。']);
      expect(report.issues, isEmpty);
    });

    test('重复的括号补充说明会被指出来', () {
      final report = analyzeAiTextQuality([
        'a看到他的技能（几百个技能），大受震惊。',
        'b看到a震惊，也看到了（几百个技能）。',
      ]);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiTextQualityKind.repeatedParenthetical);
      expect(issue.paragraphIndex, 1);
      expect(issue.peerParagraphIndex, 0);
      expect(issue.text, '（几百个技能）');
    });

    test('嵌套括号会按整段括号比较', () {
      final report = analyzeAiTextQuality([
        '他拿出了（普通（强化）技能），放在桌上。',
        '她又拿出了（普通（强化）技能），放在桌上。',
      ]);
      final parentheticals = report.issues
          .where(
            (issue) => issue.kind == AiTextQualityKind.repeatedParenthetical,
          )
          .toList();
      expect(parentheticals, hasLength(1));
      expect(parentheticals.single.text, '（普通（强化）技能）');
      expect(parentheticals.single.searchText, '（普通（强化）技能）');
    });

    test('太短的括号补充不算重复', () {
      final report = analyzeAiTextQuality(['他叹了口气（啊）。', '他又叹了口气（啊）。']);
      expect(report.issues, isEmpty);
    });

    test('同段内重复的括号补充不算问题', () {
      final report = analyzeAiTextQuality(['他抬起头（眼里满是笑意），又低下头（眼里满是笑意）。']);
      expect(report.issues, isEmpty);
    });
  });

  group('冗余', () {
    test('相邻两句几乎说的是同一件事', () {
      final report = analyzeAiTextQuality(['他终于升到了第十五级。他也终于升到了第十五级。']);
      expect(report.issues, hasLength(1));
      final issue = report.issues.single;
      expect(issue.kind, AiTextQualityKind.redundantSentence);
      expect(issue.paragraphIndex, 0);
      expect(issue.text, '他也终于升到了第十五级');
      expect(issue.peerText, '他终于升到了第十五级');
    });

    test('信息重复的查找文本能在正文里原样命中', () async {
      const paragraph = '他终于，升到了１５级。他也终于，升到了１５级。';
      final report = analyzeAiTextQuality([paragraph]);
      final issue = report.issues.single;
      expect(issue.kind, AiTextQualityKind.redundantSentence);
      expect(issue.searchText, issue.text);
      expect(issue.searchText, contains('，'));
      expect(issue.searchText, contains('１５'));
      final found = await findInReader(const [
        ReaderFindParagraph(start: 0, text: paragraph),
      ], issue.searchText);
      expect(found.matches, isNotEmpty);
    });

    test('普通段落不报问题', () {
      final report = analyzeAiTextQuality([
        '清晨的阳光斜斜地照进院子。',
        '他推开门，看见祖母正在喂鸡。',
        '鸡群咯咯地散开，又慢慢聚拢。',
      ]);
      expect(report.issues, isEmpty);
    });
  });

  group('报告', () {
    test('分别统计重复与冗余，并列出涉及的段落', () {
      final report = analyzeAiTextQuality([
        '经过不懈的努力a升到了15级。',
        '它终于经过不懈的努力a升到了15级。',
        'a看到他的技能（几百个技能），大受震惊。',
        'b看到a震惊，也看到了（几百个技能）。',
      ]);
      expect(report.repeatCount, 2);
      expect(report.redundancyCount, 0);
      expect(report.paragraphIndices, [1, 3]);
      expect(report.isEmpty, isFalse);
    });

    test('位置指向段落里的那一句', () {
      const paragraph = '他走进房间，看到了满地的血迹。';
      final report = analyzeAiTextQuality([paragraph, paragraph]);
      final issue = report.issues.single;
      expect(paragraph.substring(issue.start, issue.end), '他走进房间，看到了满地的血迹');
    });

    test('句子首尾空白不进入位置区间', () {
      const first = '他走进房间，看到了满地的血迹。';
      const second = '  他走进房间，看到了满地的血迹。  ';
      final report = analyzeAiTextQuality([first, second]);
      final duplicate = report.issues.singleWhere(
        (issue) => issue.kind == AiTextQualityKind.duplicateSentence,
      );
      expect(duplicate.text, '他走进房间，看到了满地的血迹');
      expect(
        second.substring(duplicate.start, duplicate.end),
        '他走进房间，看到了满地的血迹',
      );
    });

    test('重复提示行按字素截断，不切断代理对', () {
      const report = AiTextQualityReport([
        AiTextQualityIssue(
          kind: AiTextQualityKind.duplicateSentence,
          paragraphIndex: 0,
          start: 0,
          end: 10,
          text: '😀😀😀😀😀',
          peerParagraphIndex: 1,
          peerStart: 0,
          peerEnd: 10,
          peerText: '😀😀😀😀😀',
          sharedText: '😀😀😀😀😀',
        ),
      ]);
      final lines = aiRepeatHintLines(report, maxExcerpt: 3);
      expect(lines.single, contains('「😀😀😀…」'));
    });
  });
}
