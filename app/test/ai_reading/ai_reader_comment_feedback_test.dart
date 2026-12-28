import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/pages/ai_reading/feedback/ai_feedback_widgets.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_feedback.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('fq_ai_comment_feedback_');
    Hive.init(tempDir.path);
    await AiStore.instance.init();
  });

  tearDownAll(() async {
    await Hive.close();
    try {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    } catch (_) {
      // Windows 临时目录偶尔会被占用，清理失败不影响测试结果。
    }
  });

  test('读者反馈记成漏改反馈，保留来源但不再重复记录', () async {
    final content = ChapterContent(
      blocks: const [
        ChapterParagraph('他推开门，屋里静得可怕。'),
        ChapterParagraph('灯还亮着，没有人。'),
      ],
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '第一章');
    final paragraph = snapshot.paragraphs.first;
    final quoted = '屋里静得可怕';
    final start = paragraph.indexOf(quoted);
    final service = AiFeedbackService(store: AiStore.instance);

    final created = await service.addFromReaderComment(
      bookId: 'book-reader-feedback',
      chapterId: 'chapter-1',
      snapshot: snapshot,
      paragraphIndex: 0,
      start: start,
      end: start + quoted.length,
      comment: '这里是不是写错了？',
      isAuthor: true,
    );

    expect(created.source, AiFeedbackSource.readerComment);
    expect(created.kind, AiFeedbackKind.missedChange);
    expect(created.anchor.sourceText, quoted);
    expect(created.anchor.paragraphIndex, 0);
    expect(created.anchor.sourceStart, start);
    expect(created.anchor.sourceEnd, start + quoted.length);
    expect(created.comment, '这里是不是写错了？');
    expect(created.protectionEnabled, isFalse);
    expect(created.originalObservation?['readerAuthor'], isTrue);
    expect(aiFeedbackSourceLabel(created), '读者评论（作者）');

    final aggregate = await service.aggregateForChapter(
      bookId: 'book-reader-feedback',
      chapterId: 'chapter-1',
      canonicalVersion: snapshot.canonicalVersion,
      canonicalHash: snapshot.canonicalHash,
    );
    expect(aggregate, isNotNull);
    expect(aggregate!.cases, hasLength(1));
    expect(aggregate.protections, isEmpty);

    await expectLater(
      service.addFromReaderComment(
        bookId: 'book-reader-feedback',
        chapterId: 'chapter-1',
        snapshot: snapshot,
        paragraphIndex: 0,
        start: start,
        end: start + quoted.length,
        comment: '这里是不是写错了？',
      ),
      throwsA(isA<AiFeedbackConflict>()),
    );
  });

  test('读者反馈引用切在字素簇中间时拒绝保存', () async {
    final content = ChapterContent(blocks: const [ChapterParagraph('😀他推开门。')]);
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '第一章');
    expect(snapshot.paragraphs.single, '😀他推开门。');
    final service = AiFeedbackService(store: AiStore.instance);

    await expectLater(
      service.addFromReaderComment(
        bookId: 'book-grapheme',
        chapterId: 'chapter-1',
        snapshot: snapshot,
        paragraphIndex: 0,
        start: 1,
        end: 5,
        comment: '这里不对',
      ),
      throwsA(isA<AiFeedbackConflict>()),
    );

    final created = await service.addFromReaderComment(
      bookId: 'book-grapheme',
      chapterId: 'chapter-1',
      snapshot: snapshot,
      paragraphIndex: 0,
      start: 0,
      end: 2,
      comment: '这里不对',
    );
    expect(created.anchor.sourceText, '😀');
  });

  test('提示词优化跳过读者评论来源的反馈', () async {
    final now = DateTime(2026, 12, 22);
    AiFeedbackCase makeCase(String id, AiFeedbackSource source) =>
        AiFeedbackCase(
          feedbackId: id,
          bookId: 'book',
          chapterId: 'chapter',
          canonicalVersion: 1,
          canonicalHash: 'hash',
          anchor: const AiSourceAnchor(
            sourceStart: 0,
            sourceEnd: 2,
            paragraphIndex: 0,
            sourceText: '天色',
          ),
          kind: AiFeedbackKind.missedChange,
          assertion: const AiFeedbackAssertion(type: 'manual_review'),
          comment: '说明',
          source: source,
          caseRevision: 1,
          history: const [],
          status: AiFeedbackStatus.active,
          protectionEnabled: false,
          createdAt: now,
          updatedAt: now,
        );

    final cases = [
      makeCase('manual', AiFeedbackSource.edit),
      makeCase('selection', AiFeedbackSource.missedSelection),
      makeCase('reader', AiFeedbackSource.readerComment),
    ];
    final usable = aiFeedbackCasesForPromptOptimization(cases);
    expect(usable.map((item) => item.feedbackId), ['manual', 'selection']);
  });

  test('反馈来源可序列化，旧数据默认按 AI 修改解析', () {
    final now = DateTime(2026, 12, 22);
    final reader = AiFeedbackCase(
      feedbackId: 'fb_reader',
      bookId: 'book',
      chapterId: 'chapter',
      canonicalVersion: 1,
      canonicalHash: 'hash',
      anchor: const AiSourceAnchor(
        sourceStart: 1,
        sourceEnd: 4,
        paragraphIndex: 0,
        sourceText: '屋里静',
      ),
      kind: AiFeedbackKind.missedChange,
      assertion: const AiFeedbackAssertion(type: 'manual_review'),
      comment: '读者留言',
      source: AiFeedbackSource.readerComment,
      caseRevision: 1,
      history: const [],
      status: AiFeedbackStatus.active,
      protectionEnabled: false,
      createdAt: now,
      updatedAt: now,
      originalObservation: const {'readerAuthor': false},
    );

    final parsed = AiFeedbackCase.fromJson(reader.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.source, AiFeedbackSource.readerComment);
    expect(aiFeedbackSourceLabel(parsed), '读者评论');

    final legacy = Map<String, dynamic>.of(reader.toJson())..remove('source');
    expect(AiFeedbackCase.fromJson(legacy)!.source, AiFeedbackSource.edit);

    final rebound = AiFeedbackService.rebindAggregate(
      aggregate: AiFeedbackAggregate(
        bookId: 'book',
        chapterId: 'chapter',
        canonicalVersion: 1,
        canonicalHash: 'hash',
        aggregateRevision: 1,
        cases: [reader],
        protections: const [],
        updatedAt: now,
      ),
      bookId: 'book-2',
      chapterId: 'chapter-2',
    );
    expect(rebound.cases.single.source, AiFeedbackSource.readerComment);
  });
}
