import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_protocol.dart';
import 'package:fqapp/services/ai_reading/ai_prompt.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

AiChapterSnapshot _snapshot(String text) =>
    AiChapterSnapshotBuilder.fromContent(
      ChapterContent(blocks: [ChapterParagraph(text)]),
      '',
    );

String _edit(String original, String replacement, {String category = '错别字'}) =>
    '{"edits":[{"original":"$original","replacement":"$replacement",'
    '"category":"$category","reason":"测试"}]}';

void main() {
  group('number/term guard', () {
    test('rejects a term changed right after a number', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator().validateContent(
        _edit('113魂力', '113分魂力'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiTermDigitMutatedCode);
      expect(result.errors.single.editIndex, 0);
    });

    test('rejects a changed number', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator().validateContent(
        _edit('113魂力', '114魂力'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiTermDigitMutatedCode);
    });

    test('rejects a number that turned into a chinese numeral', () {
      final snapshot = _snapshot('他在3楼。');
      final result = const AiValidator().validateContent(
        _edit('3楼', '三楼'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiTermDigitMutatedCode);
    });

    test('rejects a term changed by an edit that leaves out the number', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator().validateContent(
        _edit('魂力', '分魂力'),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiTermDigitMutatedCode);
    });

    test('keeps a missing character fix right after a number', () {
      final snapshot = _snapshot('他买了3个苹果。');
      final result = const AiValidator().validateContent(
        _edit('3个苹果', '3个红苹果'),
        snapshot,
      );
      expect(result.valid, isTrue);
      expect(result.spans.single.replacement, '3个红苹果');
    });

    test('keeps a whitespace change right after a number', () {
      final snapshot = _snapshot('他在3楼。');
      final result = const AiValidator().validateContent(
        _edit('3楼', '3 楼'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('keeps a whitespace-only edit of a term right after a number', () {
      final snapshot = _snapshot('他在3楼。');
      final result = const AiValidator().validateContent(
        _edit('楼', ' 楼'),
        snapshot,
      );
      expect(result.valid, isTrue);
      expect(
        result.errors.map((error) => error.code),
        isNot(contains(kAiTermDigitMutatedCode)),
      );
    });

    test('keeps a punctuation change right after a number', () {
      final snapshot = _snapshot('1、标题');
      final result = const AiValidator().validateContent(
        _edit('1、标题', '1.标题'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('keeps a punctuation change in a span right after a number', () {
      final snapshot = _snapshot('3、标题');
      final result = const AiValidator().validateContent(
        _edit('、标题', '。标题'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('keeps full width digits as the same number', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator().validateContent(
        _edit('113魂力', '１１３魂力'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('allows deleting a whole repeated sentence containing a number', () {
      final snapshot = AiChapterSnapshotBuilder.fromContent(
        ChapterContent(
          blocks: const [
            ChapterParagraph('他修炼了整整三年，终于突破了。'),
            ChapterParagraph('他修炼了整整三年，终于突破了！'),
          ],
        ),
        '',
      );
      final result = const AiValidator().validateContent(
        _edit('他修炼了整整三年，终于突破了！', ''),
        snapshot,
      );
      expect(result.valid, isTrue);
      expect(
        result.errors.map((error) => error.code),
        isNot(contains(kAiTermDigitMutatedCode)),
      );
    });

    test('rejects deleting the term right after a number', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator().validateContent(
        _edit('魂力', ''),
        snapshot,
      );
      expect(result.valid, isFalse);
      expect(result.errors.single.code, kAiTermDigitMutatedCode);
    });

    test('leaves edits without numbers alone', () {
      final snapshot = _snapshot('他门走了进来。');
      final result = const AiValidator().validateContent(
        _edit('他门', '他们'),
        snapshot,
      );
      expect(result.valid, isTrue);
    });

    test('allows censored word recovery to complete a masked term', () {
      final snapshot = _snapshot('他凝聚了113*****魂力。');
      final restored = const AiValidator().validateContent(
        _edit('113*****魂力', '113点魂力', category: '屏蔽词还原'),
        snapshot,
      );
      expect(restored.valid, isTrue);
      final rejected = const AiValidator().validateContent(
        _edit('113*****魂力', '113点魂力'),
        snapshot,
      );
      expect(rejected.valid, isFalse);
      expect(rejected.errors.single.code, kAiTermDigitMutatedCode);
    });

    test('can be turned off for user approved edits', () {
      final snapshot = _snapshot('他凝聚了113魂力。');
      final result = const AiValidator(
        guardNumberTerms: false,
      ).validateContent(_edit('113魂力', '113分魂力'), snapshot);
      expect(result.valid, isTrue);
    });
  });

  test('revalidate drops only the rejected edit', () {
    final snapshot = _snapshot('他凝聚了113魂力，也买了3个苹果。');
    final edits = [
      const AiRawEdit(
        original: '113魂力',
        replacement: '113分魂力',
        category: '错别字',
        reason: '测试',
      ),
      const AiRawEdit(
        original: '3个苹果',
        replacement: '3个红苹果',
        category: '错别字',
        reason: '测试',
      ),
    ];
    final validation = const AiValidator().validateContent(
      jsonEncode({'edits': edits.map((e) => e.toJson()).toList()}),
      snapshot,
    );
    expect(validation.valid, isFalse);
    final dropped = <AiRawEdit>[];
    final cleaned = aiRevalidateWithoutGuardedEdits(
      edits,
      validation,
      snapshot,
      droppedOut: dropped,
    );
    expect(cleaned.$2.valid, isTrue);
    expect(cleaned.$1.length, 1);
    expect(cleaned.$1.single.original, '3个苹果');
    expect(dropped.single.original, '113魂力');
  });

  test('repair turn explains the number/term rule', () {
    final guarded = aiBuildRepairMessage([
      const AiValidationIssue(code: kAiTermDigitMutatedCode, editIndex: 0),
    ]);
    expect(guarded, contains(kAiTermDigitMutatedCode));
    expect(guarded, contains('放弃这些修改项'));
    expect(guarded, isNot(contains('不要把错误项删掉')));

    final plain = aiBuildRepairMessage([
      const AiValidationIssue(code: 'ORIGINAL_NOT_FOUND', editIndex: 0),
    ]);
    expect(plain, contains('不要把错误项删掉后只返回剩余项'));
    expect(plain, isNot(contains('放弃这些修改项')));
  });

  test('default behaviour prompt forbids changing numbers and terms', () {
    expect(kAiDefaultBehaviorPrompt, contains('不得改动数字本身'));
    expect(kAiDefaultBehaviorPrompt, contains('113魂力'));
  });
}
