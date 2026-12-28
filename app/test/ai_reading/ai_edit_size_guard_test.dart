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

String _edit(String original, String replacement, {String category = '错别字'}) =>
    '{"edits":[{"original":"$original","replacement":"$replacement",'
    '"category":"$category","reason":"测试"}]}';

void main() {
  group('改动幅度护栏', () {
    test('覆盖的原文太长会被挡下', () {
      final long = '甲' * 61;
      final snapshot = _snapshot(['$long。']);
      final result = const AiValidator().validateContent(
        _edit(long, '乙'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiEditTooLargeCode);
      expect(result.errors.single.editIndex, 0);
    });

    test('改写膨胀太多会被挡下', () {
      final snapshot = _snapshot(['他慢慢走进那间屋子。']);
      final result = const AiValidator().validateContent(
        _edit('他慢慢走进那间屋子。', '他终于慢慢推开那扇落满灰尘的旧木门走了进去。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiEditTooLargeCode);
    });

    test('删掉一整句重复不受覆盖上限限制', () {
      final long = '甲' * 70;
      final snapshot = _snapshot(['$long。${'乙' * 70}']);
      final result = const AiValidator().validateContent(
        _edit(long, ''),
        snapshot,
      );
      expect(
        result.errors.map((e) => e.code),
        isNot(contains(kAiEditTooLargeCode)),
      );
    });

    test('删得太长仍然被挡下', () {
      final long = '甲' * 130;
      final snapshot = _snapshot(['$long。${'乙' * 130}']);
      final result = const AiValidator().validateContent(
        _edit(long, ''),
        snapshot,
      );
      expect(result.errors.single.code, kAiEditTooLargeCode);
    });

    test('短句加一两个字不受影响', () {
      final snapshot = _snapshot(['他很生气。']);
      final result = const AiValidator().validateContent(
        _edit('他很生气', '他有点生气'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('极短原文不能扩写成整句长句', () {
      final snapshot = _snapshot(['他走了。']);
      final result = const AiValidator().validateContent(
        _edit('他走了', '他慢慢转身离开了那间昏暗的屋子。'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiEditTooLargeCode);
    });

    test('保留掩码占位符的改写不算屏蔽词还原', () {
      final snapshot = _snapshot(['他得到了*****的力量，感觉*****。']);
      final result = const AiValidator().validateContent(
        _edit(
          '他得到了*****的力量，感觉*****。',
          '他得到了*****的力量，感觉*****，并继续写了一大段完全无关的扩写内容。',
          category: '屏蔽词还原',
        ),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.map((e) => e.code), contains(kAiEditTooLargeCode));
    });

    test('改错别字不受影响', () {
      final snapshot = _snapshot(['他己经走了。']);
      final result = const AiValidator().validateContent(
        _edit('己经', '已经'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('删掉一整句重复不算改得太多', () {
      final snapshot = _snapshot(['他经过三年的苦修终于升到了第十五级。他经过三年的苦修终于升到了第十五级。']);
      final result = const AiValidator().validateContent(
        _edit('到了第十五级。他经过三年的苦修终于升到了第十五级。', '到了第十五级。'),
        snapshot,
      );
      expect(
        result.errors.map((e) => e.code),
        isNot(contains(kAiEditTooLargeCode)),
      );
      expect(result.valid, isTrue);
    });

    test('去屏蔽词还原不受这条护栏限制', () {
      // 原文确实带可见掩码痕迹，才允许按屏蔽词还原豁免。
      final long = '${'甲' * 30}*****${'甲' * 26}';
      final snapshot = _snapshot(['$long。']);
      final result = const AiValidator().validateContent(
        _edit(
          long,
          '乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙',
          category: '屏蔽词还原',
        ),
        snapshot,
      );
      expect(
        result.errors.map((e) => e.code),
        isNot(contains(kAiEditTooLargeCode)),
      );
    });

    test('原文没有掩码痕迹时，自称屏蔽词还原也挡下超长改写', () {
      final long = '甲' * 61;
      final snapshot = _snapshot(['$long。']);
      final result = const AiValidator().validateContent(
        _edit(
          long,
          '乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙',
          category: '屏蔽词还原',
        ),
        snapshot,
      );
      expect(result.errors.map((e) => e.code), contains(kAiEditTooLargeCode));
    });

    test('长句里只改少量字可以通过覆盖上限', () {
      final original = '${'甲' * 35}错${'甲' * 34}';
      final replacement = '${'甲' * 35}对${'甲' * 34}';
      final snapshot = _snapshot(['$original。']);
      final result = const AiValidator().validateContent(
        _edit(original, replacement),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('长句里两处相隔较远的错字可以一起改', () {
      final original = '${'甲' * 30}错${'甲' * 30}错${'甲' * 20}';
      final replacement = '${'甲' * 30}对${'甲' * 30}对${'甲' * 20}';
      final snapshot = _snapshot(['$original。']);
      final result = const AiValidator().validateContent(
        _edit(original, replacement),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('长句里三处错字仍然被挡下', () {
      final original = '${'甲' * 25}错${'甲' * 15}错${'甲' * 15}错${'甲' * 10}';
      final replacement = '${'甲' * 25}对${'甲' * 15}对${'甲' * 15}对${'甲' * 10}';
      final snapshot = _snapshot(['$original。']);
      final result = const AiValidator().validateContent(
        _edit(original, replacement),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.map((e) => e.code), contains(kAiEditTooLargeCode));
    });

    test('长句大段改写仍被挡下', () {
      final original = '甲' * 70;
      final replacement = '乙' * 70;
      final snapshot = _snapshot(['$original。']);
      final result = const AiValidator().validateContent(
        _edit(original, replacement),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.map((e) => e.code), contains(kAiEditTooLargeCode));
    });
  });

  group('修复轮文案', () {
    test('改得太多要说明怎么收窄', () {
      final message = aiBuildRepairMessage([
        const AiValidationIssue(code: kAiEditTooLargeCode, editIndex: 0),
      ]);
      expect(message, contains(kAiEditTooLargeCode));
      expect(message, contains('最短片段'));
      expect(message, contains('不要改写或扩写句子'));
    });

    test('展示层会丢掉改得太多的修改', () {
      final long = '甲' * 61;
      final snapshot = _snapshot(['$long。']);
      final validation = const AiValidator().validateContent(
        _edit(long, '乙'),
        snapshot,
      );
      expect(validation.valid, isFalse);
      final (edits, result) = aiRevalidateWithoutGuardedEdits(
        const [
          AiRawEdit(
            original:
                '甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲甲',
            replacement: '乙',
            category: '错别字',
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
}
