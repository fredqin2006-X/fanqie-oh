import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/plugin_novel_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/plugin_manager.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://books.example.test',
  bookSourceName: '测试书源',
);
const _book = LegadoBookItem(
  sourceUrl: 'https://books.example.test',
  sourceName: '测试书源',
  bookUrl: 'https://books.example.test/b',
  name: '测试小说',
);
const _plugin = InstalledPlugin(
  id: 'test.plugin',
  name: '测试插件',
  version: '1',
  author: '',
  description: '',
  zipPath: '',
  capabilities: ['detail', 'chapters', 'content'],
  httpHosts: [],
  signedRequestHosts: [],
  trustLevel: 'unsigned',
  enabled: true,
);
const _chapters = [
  LegadoChapterItem(
    index: 0,
    title: '新增章节',
    url: 'https://books.example.test/new',
  ),
  LegadoChapterItem(
    index: 1,
    title: '上次阅读',
    url: 'https://books.example.test/saved',
  ),
];

class _SourceService extends Fake implements LegadoBookService {
  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;
  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => _chapters;
}

class _Routes extends NavigatorObserver {
  Route<dynamic>? replacement;
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    replacement = newRoute;
  }
}

void main() {
  late Directory directory;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('recent-source-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  for (final legado in [true, false]) {
    for (final scenario in ['reordered', 'removed', 'legacy', 'normal tap']) {
      testWidgets('${legado ? "Legado" : "plugin"} resume: $scenario', (
        tester,
      ) async {
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        final bookId = legado
            ? _book.scopedBookId
            : historyStorageKeyFor('b', 'book', source: _plugin.id);
        await tester.runAsync(
          () => LibraryStore.instance.addHistory({
            'id': bookId,
            'kind': 'book',
            'episode': scenario == 'legacy' ? 1 : 0,
            if (scenario != 'legacy')
              'chapterId': scenario == 'removed'
                  ? 'gone'
                  : _chapters.last.chapterId,
          }),
        );
        final observer = _Routes();
        final resume = scenario != 'normal tap';
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [observer],
            home: legado
                ? LegadoBookDetailPage(
                    source: _source,
                    book: _book,
                    autoOpenReader: resume,
                    service: _SourceService(),
                  )
                : PluginNovelDetailPage(
                    plugin: _plugin,
                    bookId: 'b',
                    initialTitle: _book.name,
                    autoOpenReader: resume,
                    detailLoader: (_, id) async => PluginBookDetail.fromJson({
                      'bookId': id,
                      'title': _book.name,
                    }),
                    chaptersLoader: (_, _) async => [
                      for (final ch in _chapters)
                        PluginChapterItem(
                          chapterId: ch.chapterId,
                          title: ch.title,
                          index: ch.index,
                          volume: '',
                        ),
                    ],
                  ),
          ),
        );
        await tester.idle();
        if (!resume || scenario == 'removed') {
          expect(observer.replacement, isNull);
          await tester.pumpAndSettle();
          expect(find.textContaining('新增章节'), findsWidgets);
          return;
        }
        // Capture the production route before mounting a live source reader.
        final route = observer.replacement! as MaterialPageRoute;
        final page =
            route.builder(tester.element(find.byType(MaterialApp)))
                as ReaderPage;
        expect(page.bookId, bookId);
        expect(page.startIndex, 1);
        expect(page.chapters[page.startIndex].itemId, _chapters.last.chapterId);
        expect(page.chapterLoader, isNotNull);
      });
    }
  }
}
