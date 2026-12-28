import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/ai_reading/ai_reader_sheet.dart';
import 'package:fqapp/services/ai_reading/ai_apply.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_comment_hints.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_display_composition.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/text_replacement_engine.dart';

AiChapterView _view(List<ChapterParagraph> paragraphs) {
  final content = ChapterContent(blocks: paragraphs);
  final snapshot = AiChapterSnapshotBuilder.fromContent(content, '');
  return AiChapterView(
    bookId: 'book',
    chapterId: 'chapter',
    snapshot: snapshot,
    composition: AiCompositionResult(
      replacement: TextReplacementResult(
        source: content,
        content: content,
        snapshotRevision: 0,
      ),
      snapshot: snapshot,
      displayRevision: 0,
    ),
    mode: AiDisplayMode.aiOptimized,
    status: 'AI 校对完成',
    aiEnabled: true,
    consent: true,
  );
}

Future<void> _openSheet(
  WidgetTester tester,
  AiChapterView view, {
  void Function()? onQuality,
  void Function()? onPunctuation,
  Future<AiTaskResult?> Function(bool forceRefresh)? onRefresh,
  Future<List<AiCommentHint>> Function()? commentHintsLoader,
  Future<List<String>> Function()? previousParagraphsLoader,
  Future<void> Function(AiCommentHint hint)? onSaveCommentHint,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAiReaderSheet(
              context,
              controller: AiReadingController.instance,
              view: view,
              preset: ReaderThemePreset.light,
              bookId: 'book',
              bookTitle: '书名',
              chapterId: 'chapter',
              chapterTitle: '第一章',
              temporaryOriginal: false,
              onRefresh: onRefresh ?? (_) async => null,
              onModeChanged: (_) async {},
              onTemporaryOriginalChanged: (_) async {},
              onOpenEdit: (_) {},
              onPreviewBlocked: (_) {},
              onOpenQualityIssue: (_) => onQuality?.call(),
              onOpenPunctuationIssue: (_) => onPunctuation?.call(),
              commentHintsLoader: commentHintsLoader,
              previousParagraphsLoader: previousParagraphsLoader,
              onSaveCommentHint: onSaveCommentHint,
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );

  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('重复与冗余会列在 AI 校对面板里', (tester) async {
    var opened = 0;
    await _openSheet(
      tester,
      _view(const [
        ChapterParagraph('经过不懈的努力a升到了15级。'),
        ChapterParagraph('它终于经过不懈的努力a升到了15级。'),
      ]),
      onQuality: () => opened++,
    );

    expect(find.text('重复与冗余（1）'), findsOneWidget);
    expect(find.textContaining('重复表达'), findsOneWidget);
    expect(find.textContaining('与正文第1段重复'), findsOneWidget);

    await tester.tap(find.textContaining('重复表达'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同段内相邻句冗余不显示成与正文同一段重复', (tester) async {
    await _openSheet(
      tester,
      _view(const [ChapterParagraph('他抬头看了看窗外的天色，心里很不安。他抬头看了看窗外的天色，心里很焦躁。')]),
    );

    expect(find.text('重复与冗余（1）'), findsOneWidget);
    expect(find.textContaining('信息重复'), findsOneWidget);
    expect(find.textContaining('与同段上一句重复'), findsOneWidget);
    expect(find.textContaining('与正文第1段重复'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标点问题会列在 AI 校对面板里', (tester) async {
    var opened = 0;
    await _openSheet(
      tester,
      _view(const [ChapterParagraph('他推开门,屋里静得可怕。')]),
      onPunctuation: () => opened++,
    );

    expect(find.text('标点与符号（1）'), findsOneWidget);
    expect(find.textContaining('半角标点'), findsOneWidget);

    await tester.tap(find.textContaining('半角标点'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('问题过多时面板只列前 12 条并提示剩余数量', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _openSheet(
      tester,
      _view(<ChapterParagraph>[
        for (var i = 0; i < 16; i++) const ChapterParagraph('他走进房间，看到了满地的血迹。'),
      ]),
    );

    expect(find.text('重复与冗余（15）'), findsOneWidget);
    expect(find.textContaining('与正文第1段重复'), findsNWidgets(12));
    expect(find.textContaining('还有 3 处未列出'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标点问题过多时同样限制展示条数', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _openSheet(
      tester,
      _view(<ChapterParagraph>[
        for (var i = 0; i < 16; i++) ChapterParagraph('第$i个场景他推开门,屋里静得可怕。'),
      ]),
    );

    expect(find.text('标点与符号（16）'), findsOneWidget);
    expect(find.textContaining('半角标点'), findsNWidgets(12));
    expect(find.textContaining('还有 4 处未列出'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('被校验丢弃的修改会在面板里说明', (tester) async {
    final content = ChapterContent(blocks: const [ChapterParagraph('他推开门。')]);
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '');
    final view = AiChapterView(
      bookId: 'book',
      chapterId: 'chapter',
      snapshot: snapshot,
      composition: AiCompositionResult(
        replacement: TextReplacementResult(
          source: content,
          content: content,
          snapshotRevision: 0,
        ),
        snapshot: snapshot,
        displayRevision: 0,
        guardDroppedEdits: const [
          AiRawEdit(
            original: '他推开门。',
            replacement: '他推开。',
            category: '错别字',
            reason: '测试',
          ),
        ],
      ),
      mode: AiDisplayMode.aiOptimized,
      status: '修改未通过校验，已显示原文',
      aiEnabled: true,
      consent: true,
    );
    await _openSheet(tester, view);

    expect(
      find.byKey(const ValueKey('ai_guard_dropped_notice')),
      findsOneWidget,
    );
    expect(find.textContaining('未通过校验'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读者反馈可以记为反馈', (tester) async {
    AiCommentHint? saved;
    await _openSheet(
      tester,
      _view(const [ChapterParagraph('他推开门，屋里静得可怕。')]),
      commentHintsLoader: () async => const [
        AiCommentHint(
          paragraphIndex: 0,
          start: 4,
          end: 10,
          quoted: '屋里静得可怕',
          comment: '这里是不是写错了？',
          isAuthor: true,
        ),
      ],
      onSaveCommentHint: (hint) async {
        saved = hint;
      },
    );
    await tester.pumpAndSettle();

    expect(find.text('读者反馈（1）'), findsOneWidget);
    expect(find.text('记为反馈'), findsOneWidget);
    await tester.tap(find.text('记为反馈'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.quoted, '屋里静得可怕');
    expect(find.text('已记录'), findsOneWidget);
    expect(find.text('已记为反馈'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('刷新抛异常时只提示失败，不再追加授权提示', (tester) async {
    await _openSheet(
      tester,
      _view(const [ChapterParagraph('他推开门。')]),
      onRefresh: (_) async => throw StateError('网络错误'),
    );

    await tester.tap(find.text('立即校对'));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('校对失败：'), findsOneWidget);
    expect(find.textContaining('同意上传章节正文与读者评论'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('上一章正文加载后会列出跨章重复', (tester) async {
    await _openSheet(
      tester,
      _view(const [ChapterParagraph('他走进房间，看到了满地的血迹。')]),
      previousParagraphsLoader: () async => ['他走进房间，看到了满地的血迹。'],
    );
    await tester.pumpAndSettle();

    expect(find.text('重复与冗余（1）'), findsOneWidget);
    expect(find.textContaining('重复句'), findsOneWidget);
    expect(find.textContaining('与上一章第1段重复'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板统计按最终生效条数展示，不重复计回放剔除项', (tester) async {
    final content = ChapterContent(blocks: const [ChapterParagraph('他推开门。')]);
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '');
    const edit = AiRawEdit(
      original: '推开门',
      replacement: '拉开',
      category: '改写',
      reason: '测试',
    );
    final formal = AiFormalCacheEntry(
      bookId: 'book',
      canonicalHash: snapshot.canonicalHash,
      canonicalVersion: snapshot.canonicalVersion,
      activeRunId: 'run',
      edits: const [edit],
      status: 'success',
      generation: 1,
      updatedAt: DateTime(2026),
      sourceUtf16Length: snapshot.sourceUtf16Length,
      paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
      integrityHash: 'hash',
    );
    const appliedSpans = [
      AiEditSpan(
        editIndex: 0,
        blockIndex: 0,
        paragraphIndex: 0,
        sourceStart: 0,
        sourceEnd: 1,
        displayStart: 0,
        displayEnd: 1,
        original: '他',
        replacement: '他',
        category: '测试',
        reason: '测试',
      ),
      AiEditSpan(
        editIndex: 1,
        blockIndex: 0,
        paragraphIndex: 0,
        sourceStart: 1,
        sourceEnd: 2,
        displayStart: 1,
        displayEnd: 2,
        original: '推',
        replacement: '推',
        category: '测试',
        reason: '测试',
      ),
    ];
    final view = AiChapterView(
      bookId: 'book',
      chapterId: 'chapter',
      snapshot: snapshot,
      composition: AiCompositionResult(
        replacement: TextReplacementResult(
          source: content,
          content: content,
          snapshotRevision: 0,
        ),
        snapshot: snapshot,
        displayRevision: 0,
        applied: AiApplyResult(
          content: content,
          spans: appliedSpans,
          paragraphMaps: const {},
          finalText: '他推开门。',
          paragraphDisplayStarts: const [0],
        ),
        formal: formal,
        rawCount: 1,
        approvedCount: 2,
        guardDroppedEdits: const [edit],
      ),
      mode: AiDisplayMode.aiOptimized,
      status: '已应用 2 处修改，1 处未通过校验',
      aiEnabled: true,
      consent: true,
    );
    await _openSheet(tester, view);

    expect(find.text('0 处锁定，2 处生效，1 处未通过校验'), findsOneWidget);
    expect(find.textContaining('回放 2 处'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
