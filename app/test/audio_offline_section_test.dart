import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/widgets/audio/audio_offline_section.dart';
import 'package:fqapp/widgets/chapter_cache_sheet.dart';
import 'package:fqapp/services/chapter_cache_store.dart';

import 'support/fakes.dart';

class _StubStore implements AudioDownloadStore {
  _StubStore(this.dir);

  final Directory dir;
  final Map<String, CachedAudioChapter> chapters = {};
  final List<String> removedBooks = [];
  Completer<void>? inventoryGate;

  @override
  bool isReady = true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => dir;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {}

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {
    chapters['${chapter.itemId}|${chapter.toneId}'] = chapter;
    changes.value++;
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      chapters.containsKey('$itemId|$toneId');

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => chapters['$itemId|$toneId'];

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async {
    if (inventoryGate case final gate?) await gate.future;
    return {
      for (final entry in chapters.values)
        if (entry.bookId == bookId && entry.toneId == toneId) entry.itemId,
    };
  }

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {
    chapters.remove('$itemId|$toneId');
    changes.value++;
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {
    removedBooks.add('$bookId|$toneId');
    chapters.removeWhere(
      (_, value) => value.bookId == bookId && value.toneId == toneId,
    );
    changes.value++;
  }

  @override
  Future<int> totalBytes() async =>
      chapters.values.fold<int>(0, (sum, chapter) => sum + chapter.bytes);
}

void main() {
  late Directory temp;
  late _StubStore store;
  late AudioDownloader downloader;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-audio-section-');
    store = _StubStore(temp);
    downloader = AudioDownloader(
      store: store,
      resolve: (bookId, itemId, toneId) async => throw StateError('本用例不触发真实下载'),
    );
  });

  tearDown(() async {
    temp.deleteSync(recursive: true);
    await Future<void>.delayed(Duration.zero);
  });

  CachedAudioChapter cached(
    String itemId, {
    String bookId = 'book',
    String toneId = 'toneA',
    int bytes = 1024,
  }) => CachedAudioChapter(
    bookId: bookId,
    itemId: itemId,
    toneId: toneId,
    title: '第$itemId章',
    index: 0,
    keyHex: '00112233445566778899aabbccddeeff',
    bytes: bytes,
    filePath: '${temp.path}${Platform.pathSeparator}$itemId.m4a',
    cachedAt: 1,
  );

  Widget harness({Widget? child}) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child:
            child ??
            AudioOfflineSection(
              bookId: 'book',
              title: '测试书',
              cover: '',
              toneId: 'toneA',
              chapters: [
                Chapter(itemId: '1', title: '第1章', volumeName: ''),
                Chapter(itemId: '2', title: '第2章', volumeName: ''),
              ],
              downloader: downloader,
              store: store,
            ),
      ),
    ),
  );

  testWidgets('shows the empty state and offers the whole-book download', (
    tester,
  ) async {
    await tester.pumpWidget(harness());
    await tester.pump();

    expect(find.text('离线音频'), findsOneWidget);
    expect(find.text('尚未下载音频'), findsOneWidget);
    expect(find.text('下载剩余 2 章音频'), findsOneWidget);
    // 没有已下载内容时不提供删除。
    expect(find.byKey(const Key('audio_offline_remove')), findsNothing);
  });

  testWidgets('reports how many chapters and how much space are on disk', (
    tester,
  ) async {
    store.chapters['1|toneA'] = cached('1', bytes: 3 * 1024 * 1024);
    await tester.pumpWidget(harness());
    await tester.pump();
    await tester.pump();

    expect(find.text('已下载 1 / 2 章 · 3.0 MB'), findsOneWidget);
    expect(find.text('下载剩余 1 章音频'), findsOneWidget);
    expect(find.byKey(const Key('audio_offline_remove')), findsOneWidget);
  });

  testWidgets('offline size only includes this book and tone', (tester) async {
    const mb = 1024 * 1024;
    store.chapters['1|toneA'] = cached('1', bytes: 3 * mb);
    store.chapters['1|toneB'] = cached('1', toneId: 'toneB', bytes: 5 * mb);
    store.chapters['3|toneA'] = cached('3', bookId: 'other', bytes: 7 * mb);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const Key('audio_offline_summary'))).data,
      '已下载 1 / 2 章 · 3.0 MB',
    );
    expect(await store.totalBytes(), 15 * mb);
  });

  testWidgets('deleting asks for confirmation and calls the store', (
    tester,
  ) async {
    store.chapters['1|toneA'] = cached('1');
    await tester.pumpWidget(harness());
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(const Key('audio_offline_remove')));
    await tester.pumpAndSettle();
    expect(find.text('删除离线音频'), findsWidgets);

    await tester.tap(find.byKey(const Key('audio_offline_remove_confirm')));
    await tester.pump();
    await tester.pump();

    expect(store.removedBooks, ['book|toneA']);
    expect(find.text('尚未下载音频'), findsOneWidget);
  });

  group('audio download ranges', () {
    late _RangeDownloader queue;
    late List<Chapter> chapters;

    setUp(() {
      queue = _RangeDownloader(store);
      chapters = [
        for (var n = 1; n <= 120; n++)
          Chapter(itemId: '$n', title: '第$n章', volumeName: ''),
      ];
    });

    Future<void> open(
      WidgetTester tester,
      int index, {
      bool reverse = false,
    }) async {
      await tester.pumpWidget(
        harness(
          child: AudioOfflineSection(
            bookId: 'book',
            title: '测试书',
            cover: '',
            toneId: 'toneA',
            chapters: chapters,
            readingOrder: reverse ? chapters.reversed.toList() : chapters,
            currentIndex: index,
            downloader: queue,
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> start(WidgetTester tester) async {
      final button = find.byKey(const Key('audio_offline_start'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('starts at the current chapter in reversed reading order', (
      tester,
    ) async {
      await open(tester, 117, reverse: true);
      expect(find.textContaining('按当前顺序，从当前章起共 3 章'), findsOneWidget);
      expect(find.textContaining('118 至 120'), findsNothing);
      await start(tester);
      expect(queue.ids, ['3', '2', '1']);
      expect(
        queue.book.chapters.map((c) => c.itemId),
        chapters.map((c) => c.itemId),
      );
      expect(queue.book.toneId, 'toneA');
    });

    testWidgets('a replaced chapter does not hide whole-book backfill', (
      tester,
    ) async {
      chapters = chapters.take(3).toList();
      for (final id in ['old', '2', '3']) {
        store.chapters['$id|toneA'] = cached(id);
      }
      await open(tester, 1);
      expect(find.textContaining('已下载 2 / 3 章'), findsOneWidget);
      expect(find.textContaining('旧目录 1 章'), findsOneWidget);
      expect(find.text('所选范围已下载'), findsOneWidget);
      await tester.tap(find.text('全书'));
      await tester.pumpAndSettle();
      await start(tester);
      expect(queue.ids, ['1']);
      expect(store.removedBooks, isEmpty);
    });

    testWidgets(
      'stale-only audio can still be removed and duplicate IDs count once',
      (tester) async {
        chapters = [chapters.first, chapters.first];
        store.chapters['old|toneA'] = cached('old');
        await open(tester, 0);
        expect(find.textContaining('已下载 0 / 1 章'), findsOneWidget);
        expect(find.text('下载剩余 1 章音频'), findsOneWidget);
        await tester.tap(find.byKey(const Key('audio_offline_remove')));
        await tester.pumpAndSettle();
        expect(find.textContaining('已下载的 1 章音频'), findsOneWidget);
        await tester.tap(find.byKey(const Key('audio_offline_remove_confirm')));
        await tester.pumpAndSettle();
        expect(store.removedBooks, ['book|toneA']);
        expect(find.text('尚未下载音频'), findsOneWidget);
      },
    );

    testWidgets(
      'confirmed range survives dismissal during the final inventory check',
      (tester) async {
        await open(tester, 117);
        final gate = store.inventoryGate = Completer<void>();
        await tester.tap(find.byKey(const Key('audio_offline_start')));
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        store.chapters['119|toneA'] = cached('119');
        gate.complete();
        await tester.pumpAndSettle();
        expect(queue.ids, ['118', '120']);
        expect(queue.book.chapters, hasLength(120));
        expect(queue.book.toneId, 'toneA');
        expect(tester.takeException(), isNull);
      },
    );

    for (final size in [10, 50, 100]) {
      testWidgets(
        '$size chapters includes the current one and skips saved IDs within the range',
        (tester) async {
          store.chapters['12|toneA'] = cached('12');
          await open(tester, 10);
          await tester.tap(find.text('$size 章'));
          await tester.pumpAndSettle();
          // A background download finishes after the range was picked.
          store.chapters['13|toneA'] = cached('13');
          await start(tester);
          expect(queue.ids, [
            for (var id = 11; id < 11 + size; id++)
              if (id != 12 && id != 13) '$id',
          ]);
        },
      );
    }

    testWidgets(
      'a cached last chapter still allows downloading earlier chapters',
      (tester) async {
        store.chapters['120|toneA'] = cached('120');
        await open(tester, 119);
        expect(find.text('所选范围已下载'), findsOneWidget);
        await tester.tap(find.text('全书'));
        await tester.pumpAndSettle();
        await start(tester);
        expect(queue.ids, [for (var id = 1; id < 120; id++) '$id']);
      },
    );

    testWidgets(
      'invalid position falls back to the whole book on a narrow screen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await open(tester, -1);
        await start(tester);
        expect(queue.ids.length, 120);
        expect(queue.ids.first, '1');
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('the chapter cache sheet renders the audio section it is given', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        child: ChapterCacheSheet(
          book: CachedBook(
            id: 'book',
            title: '测试书',
            cover: '',
            chapters: [Chapter(itemId: '1', title: '第1章', volumeName: '')],
          ),
          currentIndex: 0,
          cache: MemoryChapterCache(),
          loader: (chapter) async => '',
          extraSection: const Text('离线音频占位'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('离线音频占位'), findsOneWidget);
  });
}

class _RangeDownloader extends AudioDownloader {
  _RangeDownloader(AudioDownloadStore store) : super(store: store);

  late CachedAudioBook book;
  late List<String> ids;

  @override
  Future<void> enqueue({
    required CachedAudioBook book,
    required List<Chapter> chapters,
  }) async {
    this.book = book;
    ids = chapters.map((row) => row.itemId).toList();
  }
}
