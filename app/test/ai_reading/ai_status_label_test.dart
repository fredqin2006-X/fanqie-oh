import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

import '../support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  // 在 setUpAll 里进入 test zone 后才取单例：AiReadingController 构造链会创建
  // http.Client，在 main 顶层求值会因缺少测试 binding 的 zone 而加载失败。
  late final AiSettingsStore settings;
  late final AiStore store;
  late final AiReadingController controller;
  final now = DateTime(2026, 1, 1);

  setUpAll(() async {
    mockSecureKeyStorage();
    directory = await Directory.systemTemp.createTemp('ai-status-label-');
    Hive.init(directory.path);
    settings = AiSettingsStore.instance;
    store = AiStore.instance;
    controller = AiReadingController.instance;
    await controller.init();
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  test('护栏剔除与已认可修改同时存在时只报告实际应用的修改数与剔除数', () async {
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );
    const bookId = 'status-book';
    const chapterId = 'status-chapter';
    final content = ChapterContent(
      blocks: const [ChapterParagraph('他数了数，共有113魂力。')],
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(content, '');
    const formalEdits = [
      AiRawEdit(
        original: '113魂力',
        replacement: '114魂力',
        category: '数字错误',
        reason: '数字写错了',
      ),
    ];
    expect(
      await store.putFormal(
        AiFormalCacheEntry(
          bookId: bookId,
          canonicalHash: snapshot.canonicalHash,
          canonicalVersion: snapshot.canonicalVersion,
          activeRunId: 'run-status',
          edits: formalEdits,
          status: 'success',
          generation: 1,
          updatedAt: now,
          sourceUtf16Length: snapshot.sourceUtf16Length,
          paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
          integrityHash: aiIntegrityHash(
            jsonEncode(formalEdits.map((e) => e.toJson()).toList()),
          ),
        ),
      ),
      isTrue,
    );
    const original = '他数了数，';
    final protection = AiFeedbackProtection(
      protectionId: 'p-status',
      sourceFeedbackId: 'f-status',
      sourceFeedbackRevision: 1,
      bookId: bookId,
      chapterId: chapterId,
      canonicalVersion: snapshot.canonicalVersion,
      canonicalHash: snapshot.canonicalHash,
      sourceStart: 0,
      sourceEnd: original.length,
      sourceText: original,
      paragraphIndex: 0,
      policy: AiProtectionPolicy.keepApprovedEdit,
      status: AiProtectionStatus.active,
      createdAt: now,
      updatedAt: now,
      approvedEdit: const AiApprovedEdit(
        original: original,
        replacement: '他仔细数了数，',
        sourceStart: 0,
        sourceEnd: original.length,
        paragraphIndex: 0,
        category: '语病',
        reason: '认可改法',
      ),
    );
    await store.mutateAggregate(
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

    final view = await controller.viewFor(
      bookId: bookId,
      chapterId: chapterId,
      chapterTitle: '',
      content: content,
      customSnapshot: TextReplacementSnapshot(),
    );

    expect(view.composition.guardDroppedEdits, hasLength(1));
    expect(view.composition.approvedCount, 1);
    expect(view.composition.applied?.spans.length, 1);
    expect(view.status, '已应用 1 处修改，1 处未通过校验');
    expect(view.composition.applied?.finalText, '他仔细数了数，共有113魂力。');
  });
}
