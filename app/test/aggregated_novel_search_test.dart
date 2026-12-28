import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/models/shuqi_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'searches all enabled novel providers concurrently with a bound',
    () async {
      final plugins = [
        _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
        _plugin(id: 'org.community.one', name: '社区一号'),
        _plugin(id: 'org.community.two', name: '社区二号'),
      ];
      final legadoSources = [
        _legado('https://legado-one.example.test', 'Legado 一号'),
        _legado('https://legado-two.example.test', 'Legado 二号'),
        _legado('https://legado-audio.example.test', '音频源', type: 1),
        _legado('https://legado-disabled.example.test', '已禁用源', enabled: false),
      ];
      var active = 0;
      var maximumActive = 0;
      final searchedPlugins = <String>[];
      final searchedLegado = <String>[];
      final queries = <String>[];

      Future<void> enterSource() async {
        active++;
        if (active > maximumActive) maximumActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
      }

      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => plugins,
        legadoCatalogLoader: () async => legadoSources,
        maxConcurrentSources: 2,
        sourceTimeout: const Duration(seconds: 1),
        pluginSearchLoader: (plugin, query) async {
          queries.add(query);
          searchedPlugins.add(plugin.id);
          await enterSource();
          if (plugin.id == 'org.community.two') {
            throw StateError('community is unavailable');
          }
          return [_pluginBook('same-id', 'Exact Novel')];
        },
        shuqiSearchLoader: (query) async {
          queries.add(query);
          await enterSource();
          return {
            'data': [
              _shuqiBook('same-id', 'Exact Novel'),
              _shuqiBook('same-id', 'Exact Novel duplicate'),
            ],
          };
        },
        legadoSearchLoader: (source, query) async {
          queries.add(query);
          searchedLegado.add(source.bookSourceName);
          await enterSource();
          return [
            _legadoBook(source, 'same-url', 'Exact Novel'),
            _legadoBook(source, 'same-url', 'Exact Novel duplicate'),
          ];
        },
      );

      final response = await service.search('  Exact Novel  ');

      expect(maximumActive, 2);
      expect(searchedPlugins, [
        'org.fqapp.official',
        'org.community.one',
        'org.community.two',
      ]);
      expect(searchedLegado, ['Legado 一号', 'Legado 二号']);
      expect(queries, everyElement('Exact Novel'));
      expect(response.failures, hasLength(1));
      expect(response.failures.single.sourceLabel, '社区二号');
      expect(response.entries, hasLength(5));
      expect(response.entries.map((entry) => entry.kind).toSet(), {
        AggregatedNovelSourceKind.officialPlugin,
        AggregatedNovelSourceKind.shuqi,
        AggregatedNovelSourceKind.legado,
        AggregatedNovelSourceKind.thirdPartyPlugin,
      });
      expect(
        response.entries.every((entry) => entry.title == 'Exact Novel'),
        isTrue,
      );
    },
  );

  test(
    'exact title ranks above author and fuzzy results with source-scoped IDs',
    () async {
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
          _plugin(id: 'org.third.party', name: '第三方'),
        ],
        legadoCatalogLoader: () async => [
          _legado('https://legado.example.test', 'Legado'),
        ],
        pluginSearchLoader: (plugin, query) async => [
          if (plugin.isOfficial)
            _pluginBook('shared', 'Novel Plus', author: 'Wanted')
          else ...[
            _pluginBook('shared', 'Wanted'),
            _pluginBook('shared', 'Duplicate title'),
            _pluginBook('fuzzy', 'Wanted Volume Two', author: 'Another'),
          ],
        ],
        shuqiSearchLoader: (query) async => {
          'data': [_shuqiBook('shared', 'Wanted')],
        },
        legadoSearchLoader: (source, query) async => [
          _legadoBook(source, 'same-book-url', 'Wanted'),
        ],
      );

      final result = await service.search('Wanted');

      expect(result.entries, hasLength(5));
      expect(result.entries.take(3).map((entry) => entry.title), [
        'Wanted',
        'Wanted',
        'Wanted',
      ]);
      expect(
        result.entries.first.exactMatchField(' wanted '),
        AggregatedNovelExactMatchField.title,
      );
      expect(
        result.entries[3].exactMatchField('Wanted'),
        AggregatedNovelExactMatchField.author,
      );
      expect(result.entries.last.exactMatchField('Wanted'), isNull);
      expect(result.entries.last.title, 'Wanted Volume Two');
      expect(
        result.entries.map((entry) => entry.identityKey).toSet(),
        hasLength(5),
      );
    },
  );

  test(
    'groups only matching title and author and retains every candidate ID',
    () async {
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.example.one', name: '插件长名'),
        ],
        legadoCatalogLoader: () async => const [],
        pluginSearchLoader: (plugin, query) async => [
          _pluginBook(
            'plugin-edition',
            'Shared Novel',
            author: 'Shared Author',
          ),
          _pluginBook('other-author', 'Shared Novel', author: 'Another Author'),
          _pluginBook('unknown-author', 'Shared Novel', author: ''),
        ],
        shuqiSearchLoader: (_) async => {
          'data': [
            _shuqiBook(
              'shuqi-edition',
              'shared novel',
              author: 'Shared Author',
            ),
          ],
        },
      );

      final response = await service.search('Shared Novel');
      final groups = groupNovelSearchCandidates(response.entries);
      final matchingGroup = groups.singleWhere(
        (group) => group.candidates.any(
          (candidate) => candidate.candidateId == 'plugin-edition',
        ),
      );

      expect(matchingGroup.author, 'Shared Author');
      expect(matchingGroup.candidates, hasLength(2));
      expect(
        matchingGroup.candidates.map((candidate) => candidate.sourceId).toSet(),
        {'org.example.one', 'shuqi'},
      );
      expect(
        matchingGroup.candidates.map((candidate) => candidate.candidateId),
        containsAll(['plugin-edition', 'shuqi-edition']),
      );
      expect(
        groups.where((group) => group.author == 'Another Author'),
        hasLength(1),
      );
      expect(
        groups.where(
          (group) => group.candidates.any(
            (candidate) => candidate.candidateId == 'unknown-author',
          ),
        ),
        hasLength(1),
      );
    },
  );

  test('cancellation reaches the Shuqi request handle', () async {
    final shuqiStarted = Completer<void>();
    final shuqiResult = Completer<Map<String, dynamic>>();
    var shuqiRequestCancelled = false;
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => const [],
      legadoCatalogLoader: () async => const [],
      cancellableShuqiSearchLoader: (query, request) {
        request.whenCancelled.then((_) => shuqiRequestCancelled = true);
        if (!shuqiStarted.isCompleted) shuqiStarted.complete();
        return shuqiResult.future;
      },
    );
    final cancellation = AggregatedNovelSearchCancellation();
    final pending = service.search('query', cancellation: cancellation);

    await shuqiStarted.future;
    cancellation.cancel();
    final response = await pending.timeout(const Duration(milliseconds: 100));
    await Future<void>.delayed(Duration.zero);

    expect(cancellation.shuqiRequest.isCancelled, isTrue);
    expect(shuqiRequestCancelled, isTrue);
    expect(response.entries, isEmpty);
    shuqiResult.complete({'data': []});
  });

  test(
    'cancellation returns promptly and never starts queued sources',
    () async {
      final pluginStarted = Completer<void>();
      final pluginResult = Completer<List<PluginDiscoverItem>>();
      var shuqiSearches = 0;
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
        ],
        legadoCatalogLoader: () async => const [],
        maxConcurrentSources: 1,
        pluginSearchLoader: (plugin, query) {
          if (!pluginStarted.isCompleted) pluginStarted.complete();
          return pluginResult.future;
        },
        shuqiSearchLoader: (query) async {
          shuqiSearches++;
          return {'data': []};
        },
      );
      final cancellation = AggregatedNovelSearchCancellation();
      final pendingSearch = service.search('query', cancellation: cancellation);

      await pluginStarted.future;
      cancellation.cancel();
      final response = await pendingSearch.timeout(
        const Duration(milliseconds: 100),
      );

      expect(response.entries, isEmpty);
      expect(shuqiSearches, 0);
      pluginResult.complete([_pluginBook('late', 'Late result')]);
      await Future<void>.delayed(Duration.zero);
      expect(shuqiSearches, 0);
    },
  );

  testWidgets('cancelled and stale searches cannot publish late results', (
    tester,
  ) async {
    final oldStarted = Completer<void>();
    final oldResult = Completer<List<PluginDiscoverItem>>();
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.fqapp.official', name: '官方书源', official: true),
      ],
      legadoCatalogLoader: () async => const [],
      sourceTimeout: const Duration(seconds: 5),
      pluginSearchLoader: (plugin, query) {
        if (query == 'old') {
          if (!oldStarted.isCompleted) oldStarted.complete();
          return oldResult.future;
        }
        return Future.value([_pluginBook('new-id', 'Fresh Result')]);
      },
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: 'old', searchService: service),
      ),
    );
    await tester.pump();
    await oldStarted.future;
    await tester.pump();
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    oldResult.complete([_pluginBook('late-id', 'Late Result')]);
    await tester.pumpAndSettle();
    expect(find.text('Late Result'), findsNothing);

    await tester.enterText(find.byType(TextField), 'Fresh Result');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Card),
        matching: find.text('Fresh Result'),
      ),
      findsOneWidget,
    );
    expect(find.text('官方书源 · 官方'), findsOneWidget);
    expect(find.text('书名精确匹配'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Unsubmitted query');
    await tester.pump();
    expect(find.text('书名精确匹配'), findsNothing);
    expect(find.text('Fresh Result'), findsNothing);
  });

  testWidgets('墨水屏切换时聚合搜索移除和恢复插件短剧结果', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (_, _) async => [
        _pluginBook('book', '普通图书'),
        PluginDiscoverItem.fromJson({
          'bookId': 'video',
          'title': '热播剧集',
          'category': '都市',
          'tags': ['都市', '短剧'],
        }),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(initialQuery: '作品', searchService: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('热播剧集'), findsOneWidget);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('普通图书'), findsOneWidget);
    expect(find.text('热播剧集'), findsNothing);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('热播剧集'), findsOneWidget);
  });

  testWidgets('exact author results show an author-specific badge', (
    tester,
  ) async {
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (plugin, query) async => [
        _pluginBook(
          'author-match',
          'A Different Novel',
          author: 'Target Author',
        ),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'Target Author',
          searchService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('A Different Novel'), findsOneWidget);
    expect(find.text('作者精确匹配'), findsOneWidget);
  });

  testWidgets('editing the query cancels Shuqi and drops stale results', (
    tester,
  ) async {
    final oldStarted = Completer<void>();
    final oldResult = Completer<Map<String, dynamic>>();
    BackendRequest? oldRequest;
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => const [],
      legadoCatalogLoader: () async => const [],
      cancellableShuqiSearchLoader: (query, request) {
        if (query == 'old query') {
          oldRequest = request;
          if (!oldStarted.isCompleted) oldStarted.complete();
          return oldResult.future;
        }
        return Future.value({
          'data': [_shuqiBook('fresh-id', 'Fresh Result')],
        });
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'old query',
          searchService: service,
        ),
      ),
    );
    await tester.pump();
    await oldStarted.future;
    expect(find.text('取消'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Fresh Result');
    await tester.pump();
    expect(oldRequest!.isCancelled, isTrue);
    expect(find.text('取消'), findsNothing);

    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('条目 ID：fresh-id'), findsOneWidget);

    oldResult.complete({
      'data': [_shuqiBook('late-id', 'Late Old Result')],
    });
    await tester.pumpAndSettle();
    expect(find.text('Late Old Result'), findsNothing);
    expect(find.textContaining('条目 ID：fresh-id'), findsOneWidget);
  });

  testWidgets('exact-only mode filters out fuzzy title and author results', (
    tester,
  ) async {
    final service = AggregatedNovelSearchService(
      pluginCatalogLoader: () async => [
        _plugin(id: 'org.example.reader', name: '社区书源'),
      ],
      legadoCatalogLoader: () async => const [],
      pluginSearchLoader: (plugin, query) async => [
        _pluginBook('title-match', 'Target Query', author: 'Another Author'),
        _pluginBook('author-match', 'Another Title', author: 'Target Query'),
        _pluginBook('fuzzy-match', 'Target Query Volume Two', author: 'Other'),
      ],
      shuqiSearchLoader: (_) async => {'data': []},
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LegadoSearchPage(
          initialQuery: 'Target Query',
          searchService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Target Query Volume Two'), findsOneWidget);

    await tester.tap(find.byKey(const Key('novel-search-exact-only-mode')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(Card),
        matching: find.textContaining('条目 ID：title-match'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('条目 ID：author-match'), findsOneWidget);
    expect(find.text('Another Title'), findsOneWidget);
    expect(find.text('Target Query Volume Two'), findsNothing);

    await tester.tap(find.byKey(const Key('novel-search-exact-only-mode')));
    await tester.pumpAndSettle();
    expect(find.text('Target Query Volume Two'), findsOneWidget);
  });

  group('bookshelf result badges', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'aggregated-search-shelf-',
      );
      Hive.init(directory.path);
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    testWidgets('uses the matching plugin source identity, not the book ID', (
      tester,
    ) async {
      const pluginId = 'org.example.reader';
      await tester.runAsync(
        () => ShelfStore.instance.add(
          _shelfItem(id: 'shared-book-id', source: 'org.example.other'),
        ),
      );
      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [_plugin(id: pluginId, name: '社区书源')],
        legadoCatalogLoader: () async => const [],
        pluginSearchLoader: (plugin, query) async => [
          _pluginBook('shared-book-id', 'Shelf Match'),
        ],
        shuqiSearchLoader: (_) async => {'data': []},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSearchPage(
            initialQuery: 'Shelf Match',
            searchService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已在书架'), findsNothing);

      await tester.runAsync(
        () => ShelfStore.instance.add(
          _shelfItem(id: 'shared-book-id', source: pluginId),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已在书架'), findsOneWidget);
    });

    testWidgets(
      'groups source candidates and wraps long badges on a narrow screen',
      (tester) async {
        const pluginId = 'org.example.reader';
        const longSourceName = '社区小说书源名称特别特别长用于验证窄屏布局不会溢出';
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(
          () => ShelfStore.instance.add(
            _shelfItem(id: 'plugin-edition', source: pluginId),
          ),
        );

        final service = AggregatedNovelSearchService(
          pluginCatalogLoader: () async => [
            _plugin(id: pluginId, name: longSourceName),
          ],
          legadoCatalogLoader: () async => const [],
          pluginSearchLoader: (plugin, query) async => [
            _pluginBook('plugin-edition', 'Shared Novel'),
          ],
          shuqiSearchLoader: (_) async => {
            'data': [_shuqiBook('shuqi-edition', 'shared novel')],
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: LegadoSearchPage(
              initialQuery: 'Shared Novel',
              searchService: service,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Shared Novel'), findsOneWidget);
        expect(find.textContaining('plugin-edition'), findsOneWidget);
        expect(find.textContaining('shuqi-edition'), findsOneWidget);
        expect(find.text('书名精确匹配'), findsNWidgets(2));
        expect(find.text('已在书架'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('shelf badges use each provider source and shelf ID', (
      tester,
    ) async {
      const pluginId = 'org.example.reader';
      final source = _legado(
        'https://legado-shelf.example.test',
        'Legado Shelf',
      );
      final legadoBook = _legadoBook(source, 'shared-book', 'Same Novel');
      final pluginBook = _pluginBook('shared-book', 'Same Novel');
      final shuqiItem = shuqiMediaItemFromSearch(
        _shuqiBook('shared-book', 'Same Novel'),
      );
      final items = [
        pluginBook.toMediaItem(kind: 'book', source: pluginId),
        shuqiItem,
        LegadoReaderBridge.toShelfMediaItem(source, legadoBook),
      ];
      await tester.runAsync(() async {
        for (final item in items) {
          await ShelfStore.instance.add(item);
        }
      });

      final service = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [
          _plugin(id: pluginId, name: 'Plugin Shelf'),
        ],
        legadoCatalogLoader: () async => [source],
        pluginSearchLoader: (plugin, query) async => [pluginBook],
        shuqiSearchLoader: (_) async => {
          'data': [_shuqiBook('shared-book', 'Same Novel')],
        },
        legadoSearchLoader: (source, query) async => [legadoBook],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSearchPage(
            initialQuery: 'Same Novel',
            searchService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('已在书架'), findsNWidgets(3));
      expect(find.textContaining('条目 ID：shared-book'), findsNWidgets(2));
      expect(
        find.text('来源 ID：${source.sourceKey}  ·  条目 ID：${legadoBook.bookUrl}'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

InstalledPlugin _plugin({
  required String id,
  required String name,
  bool official = false,
}) => InstalledPlugin(
  id: id,
  name: name,
  version: '1.0.0',
  author: 'test',
  description: '',
  zipPath: '/test/$id.zip',
  capabilities: const ['search', 'detail', 'chapters', 'content'],
  httpHosts: const [],
  signedRequestHosts: const [],
  trustLevel: official ? 'official' : 'unsigned_third_party',
  enabled: true,
);

PluginDiscoverItem _pluginBook(
  String id,
  String title, {
  String author = 'Author',
}) => PluginDiscoverItem(
  bookId: id,
  title: title,
  author: author,
  category: 'Fantasy',
  intro: '',
  latestChapter: '',
  status: 'ongoing',
  tags: const [],
);

Map<String, dynamic> _shuqiBook(
  String id,
  String title, {
  String author = 'Author',
}) => {'bookId': id, 'name': title, 'author': author, 'kind': 'Fantasy'};

LegadoBookSource _legado(
  String url,
  String name, {
  int type = 0,
  bool enabled = true,
}) => LegadoBookSource(
  bookSourceUrl: url,
  bookSourceName: name,
  bookSourceType: type,
  enabled: enabled,
  searchUrl: '$url/search?q={{key}}',
  ruleSearch: const LegadoSearchRule(bookList: '.book'),
);

LegadoBookItem _legadoBook(
  LegadoBookSource source,
  String urlSuffix,
  String name,
) => LegadoBookItem(
  sourceUrl: source.bookSourceUrl,
  sourceName: source.bookSourceName,
  bookUrl: '${source.bookSourceUrl}/$urlSuffix',
  name: name,
  author: 'Author',
);

MediaItem _shelfItem({required String id, required String source}) => MediaItem(
  id: id,
  title: 'Shelf item $id',
  cover: '',
  author: 'Author',
  badge: '',
  ep: '',
  kind: 'book',
  source: source,
);
