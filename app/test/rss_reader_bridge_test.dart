import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/rss_subscription.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/rss_reader_bridge.dart';
import 'package:fqapp/services/rss_subscription_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late RssSubscriptionStore store;
  late RssArticle article;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'scroll'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    directory = await Directory.systemTemp.createTemp('fqapp-rss-reader-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    store = RssSubscriptionStore();
    await store.init();
    final subscription = await store.createSubscription(
      feedUrl: 'https://example.test/feed.xml',
      title: 'Example Feed',
    );
    article = RssArticle(
      id: 'rss_reader_fixture',
      subscriptionId: subscription.id,
      subscriptionTitle: subscription.title,
      feedUrl: subscription.feedUrl,
      title: 'RSS reader article',
      summary: 'A sample article.',
      bodyText: 'The complete RSS article body.',
      publishedAt: '',
      isRead: false,
      fetchedAt: DateTime.utc(2026, 12, 14),
    );
    await store.replaceArticles(
      subscription.id,
      [article],
      feedTitle: subscription.title,
      fetchedAt: article.fetchedAt,
      expectedFeedUrl: subscription.feedUrl,
    );
  });

  tearDown(() async {
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets(
    'RSS articles open in ReaderPage and can be shelved and reopened',
    (tester) async {
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    key: const ValueKey('open-feed-article'),
                    onPressed: () => unawaited(
                      RssReaderBridge.openArticle(
                        context,
                        article,
                        store: store,
                      ),
                    ),
                    child: const Text('Open feed article'),
                  ),
                  TextButton(
                    key: const ValueKey('open-shelved-rss-article'),
                    onPressed: () => unawaited(
                      RssReaderBridge.openFromShelfOrHistory(
                        context,
                        article.toMediaItem(),
                      ),
                    ),
                    child: const Text('Open saved article'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-feed-article')));
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPage), findsOneWidget);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.bookId, article.id);
      expect(reader.localOnly, isTrue);
      expect(reader.shelfItem?.source, RssArticle.sourceId);
      expect(reader.readerStore, isNot(same(LibraryStore.instance)));
      expect(store.article(article.id)?.isRead, isTrue);
      expect(LibraryStore.instance.historySnapshot(), isEmpty);

      await _openReaderMoreMenu(tester);
      final shelfButton = find.byKey(const ValueKey('reader-shelf-button'));
      expect(shelfButton, findsOneWidget);
      await tester.tap(shelfButton);
      await _settleShelfWrite(tester, '已加入书架');
      final saved = ShelfStore.instance.recordOf(article.toMediaItem());
      expect(saved, isNotNull);
      expect(saved!.item.source, RssArticle.sourceId);
      expect(LibraryStore.instance.historySnapshot(), isEmpty);

      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('open-shelved-rss-article')));
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(
        tester.widget<ReaderPage>(find.byType(ReaderPage)).bookId,
        article.id,
      );
      expect(LibraryStore.instance.historySnapshot(), isEmpty);
    },
  );
}

Future<void> _openReaderMoreMenu(WidgetTester tester) async {
  final more = find.byKey(const ValueKey('reader-header-more'));
  if (more.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
    );
    await pumpReaderAndSettle(tester);
  }
  await tester.tap(more);
  await pumpReaderAndSettle(tester);
}

Future<void> _settleShelfWrite(WidgetTester tester, String expectedText) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (find.text(expectedText).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
  expect(find.text(expectedText), findsOneWidget);
}
