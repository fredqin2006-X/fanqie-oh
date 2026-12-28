import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/widgets/mine/mine_top_books.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';

import 'support/fakes.dart';
import 'support/mine_navigation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'reader_scroll_chapter_mode': 'replace',
      'shelfLayout': 'list',
    });
    BookOpenPreferences.instance.resetForTest();
    ShelfViewStore.instance.resetForTest();
  });

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Future<ImportedBook> prepareLocalBook(
    WidgetTester tester,
    String marker,
  ) async {
    await prepareReaderPortTestConfiguration(tester);
    final book = await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      return ImportedBookStore.instance.importBytes(
        fileName: '$marker-本地测试书.txt',
        bytes: utf8.encode('第一章 开始\n$marker 本地正文内容。\n\n第二章 继续\n更多$marker 正文。'),
      );
    });
    return book!;
  }

  Future<void> addLocalHistory(WidgetTester tester, ImportedBook book) async {
    await tester.runAsync(
      () => LibraryStore.instance.addHistory({
        'id': book.id,
        'contentId': book.id,
        'bookId': book.id,
        'kind': 'book',
        'source': 'fanqie',
        'title': book.title,
        'author': book.author,
        'ep': book.chapters.length.toString(),
        'chapterId': book.chapters.first.itemId,
        'episode': 0,
        'progress': 0.25,
        'time': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  }

  MediaItem localItem(ImportedBook book) => book.toMediaItem();

  testWidgets('openBookDetail enters the local reader without a detail page', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'direct');
    final item = localItem(book);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  key: const ValueKey('open-discover'),
                  onPressed: () => openBookDetail(context, item),
                  child: const Text('发现入口'),
                ),
                ElevatedButton(
                  key: const ValueKey('open-shelf'),
                  onPressed: () =>
                      openBookDetail(context, item, entry: BookOpenEntry.shelf),
                  child: const Text('书架入口'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    for (final key in ['open-discover', 'open-shelf']) {
      await tester.tap(find.byKey(ValueKey(key)));
      // Local book and history reads can still be pending after frames settle.
      final readerPage = find.byType(ReaderPage);
      await waitFor(tester, readerPage);
      await pumpReaderAndSettle(tester);
      expect(
        readerPage,
        findsOneWidget,
        reason: 'Reader did not open via $key',
      );
      final reader = tester.widget<ReaderPage>(readerPage);
      expect(reader.bookId, book.id);
      expect(reader.localOnly, isTrue);
      expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
      Navigator.of(tester.element(readerPage)).pop();
      await pumpReaderAndSettle(tester);
    }
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('mine reading record opens the local book in the reader', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'mine');
    await addLocalHistory(tester, book);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(tester, const MaterialApp(home: MinePage()));
    await pumpReaderAndSettle(tester);
    await openMineStatistics(tester);
    final row = find.descendant(
      of: find.byType(MineRankRow),
      matching: find.text(book.title),
    );
    await tester.scrollUntilVisible(row, 200, scrollable: statisticsScrollable);
    await tester.ensureVisible(row);
    await pumpReaderAndSettle(tester);
    await tester.tap(row);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('home continue reading opens the local book in the reader', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'home');
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await addLocalHistory(tester, book);
    await pumpReaderWidget(
      tester,
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [
                      MediaItem(
                        id: 'recommendation',
                        title: '推荐书',
                        cover: '',
                        author: '',
                        badge: '',
                        ep: '',
                        kind: 'book',
                      ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await pumpReaderAndSettle(tester);
    final row = find.byType(HomeContinueRow);
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await pumpReaderAndSettle(tester);
    await tester.tap(row);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('removing a local book from the shelf keeps history readable', (
    tester,
  ) async {
    final book = await prepareLocalBook(tester, 'shelf');
    final item = localItem(book);
    await addLocalHistory(tester, book);
    await tester.runAsync(() => ShelfStore.instance.add(item));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpReaderWidget(tester, const MaterialApp(home: LibraryPage()));
    await pumpReaderAndSettle(tester);

    final shelfRow = find.byKey(ValueKey('shelf-book-book:${book.id}'));
    expect(shelfRow, findsOneWidget);
    await tester.longPress(shelfRow);
    await pumpReaderAndSettle(tester);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('shelf-remove-action')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var i = 0; i < 60 && ShelfStore.instance.records().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await pumpReaderAndSettle(tester);
    expect(ShelfStore.instance.records(), isEmpty);
    // The imported files stay on disk so saved history is not a dead entry.
    final kept = await tester.runAsync(
      () => ImportedBookStore.instance.book(book.id),
    );
    expect(kept, isNotNull);
    expect(kept!.chapters, isNotEmpty);
    final stored = await tester.runAsync(
      () => ImportedBookStore.instance.chapterText(
        book.id,
        kept.chapters.first.itemId,
      ),
    );
    expect(stored, contains('shelf 本地正文内容'));

    await tester.tap(find.text('浏览历史'));
    await pumpReaderAndSettle(tester);
    final historyRow = find.byKey(ValueKey('shelf-book-book:${book.id}'));
    expect(historyRow, findsOneWidget);
    await tester.tap(historyRow);
    await waitFor(tester, find.byType(ReaderPage));
    await pumpReaderAndSettle(tester);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, book.id);
    expect(reader.localOnly, isTrue);
    expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });
}
