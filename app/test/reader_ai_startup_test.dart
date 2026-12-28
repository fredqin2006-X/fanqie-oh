import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';

import 'support/fakes.dart';

const _original = '甲舟停在岸边。';
const _corrected = '甲舟停在河边。';
const _openBook = 'local:ai-already-open';
const _loadingBook = 'local:ai-still-loading';

void main() {
  testWidgets('AI 存储就绪后，已打开和正在合成的章节均显示缓存校对', (tester) async {
    setSingleChapterPrefs({'reader_page_mode': 'paged'});
    await prepareReaderPortTestConfiguration(tester);
    await completeReaderIo(tester, _seedCorrections);
    final controller = AiReadingController.instance;
    expect(controller.isReady, isFalse);
    final delayed = _DelayedEngine();

    Widget reader(String bookId, {TextReplacementEngine? engine}) => Expanded(
      child: ReaderPage(
        key: ValueKey(bookId),
        bookId: bookId,
        title: '本地书',
        chapters: [Chapter(itemId: 'a', title: '甲章', volumeName: '')],
        startIndex: 0,
        localOnly: true,
        chapterLoader: (_) async => _original,
        readerStore: MemoryReaderStore(),
        chapterCache: MemoryChapterCache(),
        replacementEngine: engine,
      ),
    );

    // 两个阅读器共享同一次冷启动。第二个在读取不到缓存后暂停替换，
    // 确保就绪通知发生在它的 _loading 阶段。
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Row(
          children: [
            reader(_openBook),
            reader(_loadingBook, engine: delayed),
          ],
        ),
      ),
    );
    final pages = find.byType(ReaderPagedView);
    for (
      var i = 0;
      i < 100 && (pages.evaluate().isEmpty || !delayed.started);
      i++
    ) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(delayed.started, isTrue);
    expect(pages, findsOneWidget);
    String body(ReaderPagedView page) => page.layout.blocks[1].text;
    expect(body(tester.widget<ReaderPagedView>(pages)), _original);

    await completeReaderIo(tester, controller.init);
    expect(controller.isReady, isTrue);
    delayed.release.complete();
    await pumpReaderAndSettle(tester);
    expect(tester.widgetList<ReaderPagedView>(pages).map(body), [
      _corrected,
      _corrected,
    ]);
  });
}

Future<void> _seedCorrections() async {
  final snapshot = AiChapterSnapshotBuilder.fromContent(
    ChapterContent.fromPlainText(_original, illustrationsChecked: true),
    '甲章',
  );
  const edits = [
    AiRawEdit(
      original: _original,
      replacement: _corrected,
      category: '错别字',
      reason: '修正',
    ),
  ];
  final box = await Hive.openBox<dynamic>(AiStore.formalBoxName);
  for (final id in [_openBook, _loadingBook]) {
    await AiSettingsStore.instance.setBookOverride(id, 'enabled', true);
    final entry = AiFormalCacheEntry(
      bookId: id,
      canonicalHash: snapshot.canonicalHash,
      canonicalVersion: snapshot.canonicalVersion,
      activeRunId: 'cached',
      edits: edits,
      status: 'success',
      generation: 1,
      updatedAt: DateTime.now(),
      sourceUtf16Length: snapshot.sourceUtf16Length,
      paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
      integrityHash: aiIntegrityHash(
        jsonEncode(edits.map((e) => e.toJson()).toList()),
      ),
    );
    await box.put(
      AiStore.instance.formalKey(id, snapshot.canonicalHash),
      entry.toJson(),
    );
  }
}

class _DelayedEngine extends TextReplacementEngine {
  bool started = false;
  final release = Completer<void>();

  @override
  Future<TextReplacementResult> transform({
    required ChapterContent source,
    required String chapterTitle,
    required TextReplacementSnapshot snapshot,
    TextReplacementCancellation? cancellation,
    TextReplacementContext? context,
    TextReplacementTarget target = TextReplacementTarget.content,
    bool includeTitle = true,
  }) async {
    started = true;
    await release.future;
    return super.transform(
      source: source,
      chapterTitle: chapterTitle,
      snapshot: snapshot,
      cancellation: cancellation,
      context: context,
      target: target,
      includeTitle: includeTitle,
    );
  }
}
