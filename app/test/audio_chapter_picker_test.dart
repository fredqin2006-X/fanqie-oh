import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/widgets/audio/audio_offline_section.dart';

class _Store extends Fake implements AudioDownloadStore {
  Completer<void>? inventoryGate;
  final saved = <String>{'3'};

  @override
  final changes = ValueNotifier<int>(0);

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async {
    await inventoryGate?.future;
    return bookId == 'book' && toneId == 'voice' ? saved.toSet() : {};
  }

  @override
  Future<int> totalBytes() async => 0;

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => null;
}

class _Queue extends AudioDownloader {
  _Queue(AudioDownloadStore store) : super(store: store);

  final batches = <List<String>>[];
  CachedAudioBook? catalogue;

  @override
  Future<void> enqueue({
    required CachedAudioBook book,
    required List<Chapter> chapters,
  }) async {
    catalogue = book;
    batches.add([for (final chapter in chapters) chapter.itemId]);
  }
}

void main() {
  late _Store store;
  late _Queue queue;

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    int count = 6,
    int currentIndex = 0,
    Set<String> extraSaved = const {},
    bool reverse = false,
  }) async {
    store = _Store()..saved.addAll(extraSaved);
    queue = _Queue(store);
    final book = [
      for (var n = 1; n <= count; n++)
        Chapter(itemId: '$n', title: '第$n章', volumeName: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AudioOfflineSection(
              bookId: 'book',
              title: '测试书',
              cover: '',
              toneId: 'voice',
              chapters: book,
              currentIndex: currentIndex,
              readingOrder: reverse ? book.reversed.toList() : book,
              store: store,
              downloader: queue,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const Key('audio_offline_pick')));
  }

  Future<void> range(WidgetTester tester, String first, String last) async {
    await tester.enterText(find.byType(TextField).at(0), first);
    await tester.enterText(find.byType(TextField).at(1), last);
    await tap(tester, find.text('加入选择'));
  }

  Finder row(int index) => find.byKey(ValueKey('audio_pick_$index'));
  final confirm = find.byKey(const Key('audio_pick_confirm'));

  testWidgets(
    'old catalogue files do not hide missing chapters in the picker',
    (tester) async {
      await open(tester, count: 3, currentIndex: 1, extraSaved: {'old', '2'});
      expect(tester.widget<CheckboxListTile>(row(1)).onChanged, isNull);
      expect(tester.widget<CheckboxListTile>(row(2)).onChanged, isNull);
      await tap(tester, row(0));
      await tap(tester, confirm);
      expect(queue.batches.single, ['1']);
    },
  );

  testWidgets(
    'closing the parent during the final inventory keeps the confirmed selection',
    (tester) async {
      await open(tester);
      await range(tester, '1', '3');
      final gate = store.inventoryGate = Completer<void>();
      await tap(tester, confirm);
      expect(confirm, findsNothing);
      expect(queue.batches, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      store.saved.add('2');
      gate.complete();
      await tester.pumpAndSettle();
      expect(queue.batches.single, ['1']);
      expect(queue.catalogue!.chapters, hasLength(6));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('inclusive ranges and individual choices follow reading order', (
    tester,
  ) async {
    await open(tester, reverse: true);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(tester.widget<CheckboxListTile>(row(3)).onChanged, isNull);
    await tester.drag(row(2), const Offset(0, -160));
    await tester.pumpAndSettle();
    await tap(tester, row(5)); // chapter 1
    await range(tester, '2', '5'); // chapters 5, 4, 3 (saved), 2
    await range(tester, '2', '4'); // overlapping range
    expect(find.text('下载 4 章'), findsOneWidget);
    await tap(tester, row(2)); // uncheck 4
    store.saved.add('2'); // completed in the background
    await tap(tester, confirm);
    expect(queue.batches.single, ['5', '1']);
    expect(queue.catalogue!.chapters.map((c) => c.itemId), [
      '1',
      '2',
      '3',
      '4',
      '5',
      '6',
    ]);
    expect(queue.catalogue!.toneId, 'voice');
  });

  testWidgets('all selected chapters finish while the picker is open', (
    tester,
  ) async {
    await open(tester);
    await range(tester, '1', '3');
    store.saved.addAll(['1', '2']);
    await tap(tester, confirm);
    expect(queue.batches, isEmpty);
    expect(find.text('所选章节已全部下载'), findsOneWidget);
    expect(find.textContaining('已下载 3 / 6 章'), findsOneWidget);
  });

  testWidgets('invalid input and cancellation never enqueue chapters', (
    tester,
  ) async {
    await open(tester);
    for (final pair in [('0', '1'), ('4', '2'), ('1', '7'), ('', '2')]) {
      await range(tester, pair.$1, pair.$2);
      expect(find.textContaining('请输入'), findsOneWidget);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    }
    await range(tester, '3', '3');
    expect(find.textContaining('已全部下载'), findsOneWidget);
    await tap(tester, row(4));
    await tap(tester, find.text('清空选择'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tap(tester, row(3));
    await tap(tester, find.byTooltip('关闭'));
    expect(queue.batches, isEmpty);
  });

  testWidgets('narrow screen and long list select the last chapter lazily', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await open(tester, count: 1500);
    expect(row(1499), findsNothing);
    await range(tester, '1500', '1500');
    expect(row(1499), findsOneWidget);
    await tap(tester, confirm);
    expect(queue.batches.single, ['1500']);
    expect(tester.takeException(), isNull);
  });
}
