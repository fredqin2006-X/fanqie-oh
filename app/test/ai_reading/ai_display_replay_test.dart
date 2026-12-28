import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_display_composition.dart';
import 'package:fqapp/services/ai_reading/ai_feedback.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

/// 展示层回放已认可修改的契约：用户点过「认可」的改法不因护栏被静默剔除，
/// 模型新提交的修改仍照旧受护栏约束。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final now = DateTime(2026, 1, 1);
  var seq = 0;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('ai-replay-');
    Hive.init(directory.path);
    await AiStore.instance.init();
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  Future<AiCompositionResult> compose({
    String? paragraph,
    List<String>? paragraphs,
    List<AiRawEdit> formalEdits = const [],
    AiApprovedEdit? approved,
  }) async {
    final chapterId = 'replay-chapter-${seq++}';
    final bookId = 'replay-book-$chapterId';
    final texts = paragraphs ?? [paragraph!];
    final content = ChapterContent(
      blocks: [for (final text in texts) ChapterParagraph(text)],
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '');
    final encoded = jsonEncode(formalEdits.map((e) => e.toJson()).toList());
    final saved = await AiStore.instance.putFormal(
      AiFormalCacheEntry(
        bookId: bookId,
        canonicalHash: snapshot.canonicalHash,
        canonicalVersion: snapshot.canonicalVersion,
        activeRunId: 'run-$chapterId',
        edits: formalEdits,
        status: formalEdits.isEmpty ? 'success_empty' : 'success',
        generation: 1,
        updatedAt: now,
        sourceUtf16Length: snapshot.sourceUtf16Length,
        paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
        integrityHash: aiIntegrityHash(encoded),
      ),
    );
    expect(saved, isTrue);
    if (approved != null) {
      final protection = AiFeedbackProtection(
        protectionId: 'p-$chapterId',
        sourceFeedbackId: 'f-$chapterId',
        sourceFeedbackRevision: 1,
        bookId: bookId,
        chapterId: chapterId,
        canonicalVersion: snapshot.canonicalVersion,
        canonicalHash: snapshot.canonicalHash,
        sourceStart: approved.sourceStart,
        sourceEnd: approved.sourceEnd,
        sourceText: approved.original,
        paragraphIndex: approved.paragraphIndex,
        policy: AiProtectionPolicy.keepApprovedEdit,
        status: AiProtectionStatus.active,
        createdAt: now,
        updatedAt: now,
        approvedEdit: approved,
      );
      await AiStore.instance.mutateAggregate(
        bookId: bookId,
        chapterId: chapterId,
        canonicalVersion: snapshot.canonicalVersion,
        canonicalHash: snapshot.canonicalHash,
        mutate: (_) => AiFeedbackAggregate(
          bookId: bookId,
          chapterId: chapterId,
          canonicalVersion: snapshot.canonicalVersion,
          canonicalHash: snapshot.canonicalHash,
          aggregateRevision: 0,
          cases: const [],
          protections: [protection],
          updatedAt: now,
        ),
      );
    }
    final composition = AiDisplayComposition(
      store: AiStore.instance,
      feedback: AiFeedbackService.instance,
    );
    return composition.compose(
      bookId: bookId,
      chapterId: chapterId,
      chapterTitle: '',
      content: content,
      snapshot: snapshot,
      customSnapshot: TextReplacementSnapshot(),
      config: const AiCompositionConfig(
        aiRequestEnabled: true,
        displayMode: AiDisplayMode.aiOptimized,
      ),
    );
  }

  test('已认可且改动了数字的修改，回放时仍会展示', () async {
    const paragraph = '他数了数，共有113魂力。';
    const original = '共有113魂力。';
    final start = paragraph.indexOf(original);
    final result = await compose(
      paragraph: paragraph,
      approved: AiApprovedEdit(
        original: original,
        replacement: '共有114魂力。',
        sourceStart: start,
        sourceEnd: start + original.length,
        paragraphIndex: 0,
        category: '数字错误',
        reason: '前文写的是 114',
      ),
    );

    expect(result.error, isNull);
    expect(result.approvedCount, 1);
    expect(result.rawCount, 0);
    expect(result.guardDroppedEdits, isEmpty);
    expect(result.replacement.content.legacyText, contains('113魂力'));
    expect(result.applied?.finalText, contains('共有114魂力。'));
  });

  test('已认可但超出当前改动上限的旧改法，回放时仍会展示', () async {
    const paragraph = '天色以晚。';
    const replacement = '天色已晚，他抬头看了看窗外那片渐渐沉下来的暮色，心里忽然涌上一阵说不出的怅然。';
    final result = await compose(
      paragraph: paragraph,
      approved: const AiApprovedEdit(
        original: paragraph,
        replacement: replacement,
        sourceStart: 0,
        sourceEnd: 5,
        paragraphIndex: 0,
        category: '语病',
        reason: '旧版认可的改法',
      ),
    );

    expect(result.error, isNull);
    expect(result.approvedCount, 1);
    expect(result.guardDroppedEdits, isEmpty);
    expect(result.applied?.finalText, contains(replacement));
  });

  test('模型新提交的超长改写仍被护栏剔除', () async {
    const paragraph = '天色以晚。';
    const replacement = '天色已晚，他抬头看了看窗外那片渐渐沉下来的暮色，心里忽然涌上一阵说不出的怅然。';
    final result = await compose(
      paragraph: paragraph,
      formalEdits: const [
        AiRawEdit(
          original: paragraph,
          replacement: replacement,
          category: '语病',
          reason: '模型改写',
        ),
      ],
    );

    expect(result.guardDroppedEdits, hasLength(1));
    expect(result.applied?.finalText, paragraph);
    expect(result.replacement.content.legacyText, isNot(contains('暮色')));
  });

  test('旧缓存里的删除造成新重复时只剔掉那一条，不回退整章原文', () async {
    const first = '他慢慢地走到了城门口，停下脚步等待。他走到了城门口，停下脚步等待。';
    const second = '他推开门，屋里静得可怕。';
    final result = await compose(
      paragraphs: [first, second],
      formalEdits: const [
        AiRawEdit(
          original: '慢慢地',
          replacement: '',
          category: '重复表达',
          reason: '删除重复',
        ),
        AiRawEdit(
          original: '屋里静得可怕。',
          replacement: '屋里安静得可怕。',
          category: '语病',
          reason: '更顺',
        ),
      ],
    );

    expect(result.error, isNull);
    expect(result.guardDroppedEdits, hasLength(1));
    expect(result.guardDroppedEdits.single.original, '慢慢地');
    expect(result.rawCount, 2);
    expect(result.approvedCount, 0);
    expect(result.applied?.finalText, contains('屋里安静得可怕'));
    expect(result.applied?.finalText, contains('慢慢地'));
  });

  // 展示口径：rawCount 始终是正式缓存里的模型修改条数（formal.edits.length），
  // approvedCount 是回放展开的已认可修改条数（回放前的条数）。回放阶段被剔除的
  // 已认可修改既保留在 guardDroppedEdits 里，也不会从 approvedCount 中扣除。
  test('回放合并引入新重复句时只剔掉已认可的那条', () async {
    const paragraph = '他慢慢地走到了城门口停下来四处张望。她轻轻地点了点头没有说话然后转身走了。';
    const approvedOriginal = '她轻轻地点了点头没有说话然后转身走了';
    final start = paragraph.indexOf(approvedOriginal);
    final result = await compose(
      paragraph: paragraph,
      formalEdits: const [
        AiRawEdit(
          original: '慢慢地',
          replacement: '',
          category: '重复表达',
          reason: '删除重复',
        ),
      ],
      approved: AiApprovedEdit(
        original: approvedOriginal,
        replacement: '他走到了城门口停下来四处张望',
        sourceStart: start,
        sourceEnd: start + approvedOriginal.length,
        paragraphIndex: 0,
        category: '重复表达',
        reason: '已认可',
      ),
    );

    expect(result.error, isNull);
    expect(result.guardDroppedEdits, hasLength(1));
    expect(result.guardDroppedEdits.single.original, approvedOriginal);
    expect(result.rawCount, 1);
    expect(result.approvedCount, 1);
    expect(result.applied?.finalText, contains('他走到了城门口停下来四处张望'));
    expect(result.applied?.finalText, contains(approvedOriginal));
    expect(result.applied?.finalText, isNot(contains('慢慢地')));
  });

  test('回放合并引入新冗余时只剔掉已认可的那条', () async {
    const paragraph = '他抬头看了看窗外的天色，心里很不安。她低头整理着桌上的书本，一言不发。';
    const neighbor = '他推开门，屋里静得可怕。';
    const approvedOriginal = '她低头整理着桌上的书本，一言不发';
    final start = paragraph.indexOf(approvedOriginal);
    final result = await compose(
      paragraphs: [paragraph, neighbor],
      formalEdits: const [
        AiRawEdit(
          original: '屋里静得可怕',
          replacement: '屋里安静得可怕',
          category: '语病',
          reason: '更顺',
        ),
      ],
      approved: AiApprovedEdit(
        original: approvedOriginal,
        replacement: '他抬头看了看窗外的天色，心里很焦急',
        sourceStart: start,
        sourceEnd: start + approvedOriginal.length,
        paragraphIndex: 0,
        category: '重复表达',
        reason: '已认可',
      ),
    );

    expect(result.error, isNull);
    expect(result.guardDroppedEdits, hasLength(1));
    expect(result.guardDroppedEdits.single.original, approvedOriginal);
    expect(result.approvedCount, 1);
    expect(result.applied?.finalText, contains('屋里安静得可怕'));
    expect(result.applied?.finalText, contains(approvedOriginal));
    expect(result.applied?.finalText, isNot(contains('焦急')));
  });

  test('回放合并删掉闭引号时只剔掉已认可的那条', () async {
    const paragraph = '他说：“走吧。”';
    const neighbor = '他推开门，屋里静得可怕。';
    const approvedOriginal = '走吧。”';
    final start = paragraph.indexOf(approvedOriginal);
    final result = await compose(
      paragraphs: [paragraph, neighbor],
      formalEdits: const [
        AiRawEdit(
          original: '屋里静得可怕',
          replacement: '屋里安静得可怕',
          category: '语病',
          reason: '更顺',
        ),
      ],
      approved: AiApprovedEdit(
        original: approvedOriginal,
        replacement: '走吧。',
        sourceStart: start,
        sourceEnd: start + approvedOriginal.length,
        paragraphIndex: 0,
        category: '标点',
        reason: '已认可',
      ),
    );

    expect(result.error, isNull);
    expect(result.guardDroppedEdits, hasLength(1));
    expect(result.guardDroppedEdits.single.original, approvedOriginal);
    expect(result.approvedCount, 1);
    expect(result.applied?.finalText, contains('他说：“走吧。”'));
    expect(result.applied?.finalText, contains('屋里安静得可怕'));
  });
}
