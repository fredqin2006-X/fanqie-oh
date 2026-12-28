import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/plugin_novel_pages.dart';
import 'package:fqapp/pages/plugin_source_pages.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/services/plugin_media_router.dart';
import 'package:fqapp/widgets/home/classic_home_rank_rail.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const officialPlugin = InstalledPlugin(
    id: 'org.fqapp.novel_official',
    name: '官方全媒体书源',
    version: '1.2.2',
    author: 'fqapp',
    description: '全媒体书源',
    zipPath: '/tmp/novel.zip',
    capabilities: [
      'home',
      'search',
      'categories',
      'rankings',
      'detail',
      'chapters',
      'content',
      'bookReviews',
      'audio',
      'drama',
      'motion_comic',
      'comic',
    ],
    httpHosts: [],
    signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
    trustLevel: 'official',
    enabled: true,
    publisher: 'official:org.fqapp',
  );

  final example = PluginDiscoverItem.fromJson({
    'bookId': 'first',
    'title': '清晨的书店',
  });

  testWidgets('墨水屏切换插件频道时过滤混合推荐，忽略旧短剧请求', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    final delayed = Completer<List<PluginDiscoverItem>>();
    final channels = <String>[];
    final series = PluginDiscoverItem.fromJson({
      'bookId': 'series',
      'title': '视频作品',
      'category': '都市',
      'tags': ['都市', '短剧', '热播'],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginSourceHomeBody(
            plugin: officialPlugin,
            initialChannelId: 'drama',
            loader: (_, channel) async {
              channels.add(channel);
              if (channel == 'drama') return delayed.future;
              return [example, series];
            },
            rankingsLoader: (_, _) async => [],
          ),
        ),
      ),
    );
    expect(channels, ['drama']);
    einkModeNotifier.value = true;
    await tester.pump();
    delayed.complete([series]);
    await tester.pumpAndSettle();
    expect(channels, ['drama', 'recommend']);
    expect(find.text('短剧'), findsNothing);
    expect(find.text('漫剧'), findsNothing);
    expect(find.text('清晨的书店'), findsOneWidget);
    expect(find.text('视频作品'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('plugin_media_channel_comic')));
    await tester.pumpAndSettle();
    expect(channels.last, 'comic');
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('短剧'), findsOneWidget);
    expect(find.text('漫剧'), findsOneWidget);
    expect(channels.last, 'comic');
    expect(find.text('视频作品'), findsOneWidget);
  });

  testWidgets('墨水屏下插件分类从正在加载的短剧频道返回缓存频道', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    final delayed = Completer<List<PluginCategoryItem>>();
    await tester.pumpWidget(
      MaterialApp(
        home: PluginSourceCategoryPage(
          plugin: officialPlugin,
          loader: (_, tab) async {
            if (tab == 6) return delayed.future;
            return const [
              PluginCategoryItem(id: '1', name: '书籍分类'),
              PluginCategoryItem(id: 'd', name: '漫剧'),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plugin_category_tab_6')));
    await tester.pump();
    einkModeNotifier.value = true;
    delayed.complete(const [PluginCategoryItem(id: '6', name: '视频分类')]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plugin_category_tab_6')), findsNothing);
    expect(find.byKey(const ValueKey('plugin_category_tab_5')), findsOneWidget);
    expect(find.text('书籍分类'), findsOneWidget);
    expect(find.text('视频分类'), findsNothing);
    expect(find.text('漫剧'), findsNothing);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('漫剧'), findsOneWidget);
  });

  const dramaRank = PluginRankItem(
    rank: 1,
    bookId: 'd',
    title: '热播剧集',
    author: '作者',
    category: '都市',
    tags: ['都市', '短剧'],
  );

  testWidgets('墨水屏下旧插件卡片的点击回调无法再打开剧集', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final navigator = Navigator.of(context);
    final staleItem = dramaRank.toDiscoverItem();
    einkModeNotifier.value = true;
    unawaited(
      openPluginMediaCard(
        context,
        plugin: officialPlugin,
        item: staleItem,
        channelId: 'novel',
      ),
    );
    await tester.pump();
    expect(navigator.canPop(), isFalse);
    expect(find.byType(PluginNovelDetailPage), findsNothing);
  });

  testWidgets('墨水屏移除过滤后为空的插件首页榜单', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginSourceHomeBody(
            plugin: officialPlugin,
            loader: (_, _) async => [example],
            rankingsLoader: (_, _) async => const [dramaRank],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ClassicHomeRankRail), findsOneWidget);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(ClassicHomeRankRail), findsNothing);
    expect(find.text('清晨的书店'), findsOneWidget);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.byType(ClassicHomeRankRail), findsOneWidget);
  });

  testWidgets('墨水屏切换时插件完整榜单按分类和所有标签过滤', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    await tester.pumpWidget(
      MaterialApp(
        home: PluginSourceRankPage(
          plugin: officialPlugin,
          loader: (_) async => const [
            dramaRank,
            PluginRankItem(
              rank: 2,
              bookId: 'm',
              title: '动画系列',
              author: '',
              category: '漫剧',
            ),
            PluginRankItem(rank: 3, bookId: 'b', title: '普通图书', author: ''),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('热播剧集'), findsOneWidget);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('普通图书'), findsOneWidget);
    expect(find.text('动画系列'), findsNothing);
    expect(find.text('热播剧集'), findsNothing);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('动画系列'), findsOneWidget);
    expect(find.text('热播剧集'), findsOneWidget);
  });

  testWidgets(
    'recommendation shows TOP before the grid and ignores late board results',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(407, 904));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final channels = <String>[];
      final boards = <String>[];
      final delayed = Completer<List<PluginRankItem>>();
      PluginRankItem entry(String id) => PluginRankItem(
        rank: 1,
        bookId: id,
        title: '榜首作品-$id',
        author: '作者',
        score: '128万热度',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginSourceHomeBody(
              plugin: officialPlugin,
              hasHomeToolbar: true,
              loader: (_, channel) async {
                channels.add(channel);
                return [example];
              },
              rankingsLoader: (_, board) async {
                boards.add(board);
                if (board == 'completed') return delayed.future;
                return [entry(board)];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(channels, ['recommend']);
      expect(find.byType(ClassicHomeRankRail), findsOneWidget);
      expect(find.text('书源切换入口'), findsNothing);
      expect(find.text('排行榜'), findsNothing);
      expect(find.text('更多'), findsOneWidget);
      expect(find.text('128万热度'), findsOneWidget);
      for (final label in ['推荐榜', '完本榜', '巅峰榜', '口碑榜']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        tester.getRect(find.byType(ClassicHomeBlockMore)).center.dy,
        closeTo(tester.getRect(find.text('推荐榜')).center.dy, 1),
      );
      final positions = [
        '推荐',
        'TOP 1',
        '为你推荐',
        example.title,
      ].map((label) => tester.getTopLeft(find.text(label)).dy).toList();
      expect(positions, orderedEquals([...positions]..sort()));

      await tester.tap(find.text('完本榜'));
      await tester.pump();
      await tester.tap(find.text('推荐榜'));
      delayed.complete([entry('completed')]);
      await tester.pumpAndSettle();
      expect(find.text('榜首作品-default'), findsOneWidget);
      expect(find.text('榜首作品-completed'), findsNothing);
      await tester.tap(find.text('巅峰榜'));
      await tester.pumpAndSettle();
      expect(find.text('榜首作品-peak'), findsOneWidget);

      await tester.tap(find.text('小说'));
      await tester.pumpAndSettle();
      expect(find.byType(ClassicHomeRankRail), findsNothing);
      expect(find.text('为你推荐'), findsNothing);
      expect(find.text('书源切换入口'), findsNothing);
      await tester.tap(find.text('推荐'));
      await tester.pumpAndSettle();
      expect(find.text('榜首作品-peak'), findsOneWidget);
      expect(boards, ['default', 'completed', 'peak']);
      expect(channels, ['recommend', 'novel', 'recommend']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'plugin categories use the classic three-column layout and retain search',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final requestedTabs = <int>[];
      final searches = <String>[];
      const categoryPlugin = InstalledPlugin(
        id: 'org.fqapp.category_layout',
        name: '分类测试书源',
        version: '1',
        author: 'test',
        description: '',
        zipPath: '/tmp/categories.zip',
        capabilities: ['categories', 'search'],
        httpHosts: [],
        signedRequestHosts: [],
        trustLevel: 'official',
        enabled: true,
      );
      List<PluginCategoryItem> categories(String prefix, {int count = 6}) => [
        for (var index = 0; index < count; index++)
          PluginCategoryItem(
            id: '$prefix-$index',
            name: '$prefix-$index',
            count: index,
          ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginSourceCategoryPage(
              plugin: categoryPlugin,
              loader: (_, tab) async {
                requestedTabs.add(tab);
                return categories(tab == 1 ? '玄幻' : '都市');
              },
              searchLoader: (_, query) async {
                searches.add(query);
                return const [];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(requestedTabs, [1]);
      for (final value in [1, 2, 3, 4]) {
        expect(
          find.byKey(ValueKey('plugin_category_tab_$value')),
          findsOneWidget,
        );
      }
      expect(find.text('热门标签'), findsNWidgets(2));
      expect(find.text('1 本'), findsOneWidget);
      final chipRects = [
        for (var index = 0; index < 3; index++)
          tester.getRect(
            find.byKey(ValueKey('plugin_category_tile_玄幻-${index}_玄幻-$index')),
          ),
      ];
      for (final rect in chipRects.skip(1)) {
        expect(rect.width, closeTo(chipRects.first.width, 0.5));
      }
      expect(chipRects[0].top, closeTo(chipRects[1].top, 0.5));
      expect(chipRects[1].top, closeTo(chipRects[2].top, 0.5));
      expect(chipRects.first.height, 30);
      expect(chipRects[1].left - chipRects[0].right, closeTo(7, 0.5));

      await tester.tap(find.byKey(const ValueKey('plugin_category_tab_2')));
      await tester.pumpAndSettle();
      expect(requestedTabs, [1, 2]);
      expect(find.text('都市-0'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('plugin_category_tile_都市-0_都市-0')),
      );
      await tester.pumpAndSettle();
      expect(searches, ['都市-0']);
      final searchField = tester.widget<TextField>(
        find.byKey(const Key('search-input')),
      );
      expect(searchField.controller?.text, '都市-0');
      expect(tester.takeException(), isNull);
    },
  );

  test('plugin categories preserve optional legacy dimension aliases', () {
    for (final key in ['group', 'dimension', 'dim']) {
      expect(
        PluginCategoryItem.fromJson({'name': '女帝', key: '3145728'}).group,
        '3145728',
      );
    }
  });

  testWidgets(
    'plugin category groups scroll and collapse like the classic page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const categoryPlugin = InstalledPlugin(
        id: 'org.fqapp.category_dimensions',
        name: '维度测试书源',
        version: '1',
        author: 'test',
        description: '',
        zipPath: '/tmp/category-dimensions.zip',
        capabilities: ['categories'],
        httpHosts: [],
        signedRequestHosts: [],
        trustLevel: 'official',
        enabled: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginSourceCategoryPage(
              plugin: categoryPlugin,
              loader: (_, _) async => [
                for (var index = 0; index < 36; index++)
                  PluginCategoryItem(id: 'theme-$index', name: '题材$index'),
                const PluginCategoryItem(
                  id: 'role-1',
                  name: '女帝',
                  group: 'role',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('热门标签'), findsNWidgets(2));
      expect(find.text('角色'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('plugin_category_tile_theme-30_题材30')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('plugin_category_expand_0')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('plugin_category_tile_theme-30_题材30')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('category_dim_1')));
      await tester.pumpAndSettle();
      final list = tester.widget<ListView>(
        find.byKey(const ValueKey('plugin_category_tile_list')),
      );
      expect(list.controller!.offset, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact home keeps the first title above the dock after retry', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 130),
            child: PluginSourceHomeBody(
              plugin: officialPlugin,
              hasHomeToolbar: true,
              rankingsLoader: (_, _) async => const [],
              loader: (plugin, channel) async {
                if (++attempts == 1) throw StateError('UPSTREAM_ERROR');
                return [example];
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('UPSTREAM_ERROR'), findsNothing);
    expect(find.text('切换书源').hitTestable(), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('榜单').hitTestable(), findsNothing);
    expect(find.text('为你推荐'), findsOneWidget);
    expect(find.byType(ClassicHomeRankRail), findsNothing);
    expect(find.text('搜索'), findsNothing);
    expect(find.text('分类'), findsNothing);
    expect(
      tester.getBottomLeft(find.text(example.title)).dy,
      lessThan(640 - 72),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏过滤插件搜索里以标签标明的漫剧且保留原始结果', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    var requests = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PluginNovelSearchPage(
          plugin: officialPlugin,
          initialQuery: '作品',
          searchLoader: (_, _) async {
            requests++;
            return [
              example,
              PluginDiscoverItem.fromJson({
                'bookId': 'video',
                'title': '动画作品',
                'tags': ['都市', '漫剧'],
              }),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('动画作品'), findsOneWidget);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('清晨的书店'), findsOneWidget);
    expect(find.text('动画作品'), findsNothing);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('动画作品'), findsOneWidget);
    expect(requests, 1);
  });

  testWidgets(
    'source search focuses on entry and retries only the submitted query',
    (tester) async {
      final queries = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PluginNovelSearchPage(
            plugin: officialPlugin,
            searchLoader: (plugin, query) async {
              queries.add(query);
              if (query == '1984') throw StateError('UPSTREAM_ERROR');
              return const [];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('search-submit')))
            .onPressed,
        isNull,
      );
      await tester.enterText(field, ' 1984 ');
      await tester.pump();
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('search-submit')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(queries, ['1984']);
      expect(find.textContaining('UPSTREAM_ERROR'), findsNothing);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(queries, ['1984', '1984']);
      await tester.enterText(field, '新书名');
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(queries, ['1984', '1984', '新书名']);
      expect(find.textContaining('未找到「新书名」'), findsOneWidget);
    },
  );

  testWidgets(
    'editing and resubmitting the same keyword ignores a late failure',
    (tester) async {
      final pending = Completer<List<PluginDiscoverItem>>();
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PluginNovelSearchPage(
            plugin: officialPlugin,
            initialQuery: '书店',
            searchLoader: (plugin, query) async {
              if (++attempts == 1) return pending.future;
              return [example];
            },
          ),
        ),
      );
      await tester.pump();
      final field = find.byType(TextField);
      await tester.enterText(field, '书');
      await tester.enterText(field, '书店');
      await tester.pump();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      pending.completeError(StateError('late failure'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text(example.title), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    },
  );

  testWidgets(
    'detail opened with a preview distinguishes a failed directory from an empty one',
    (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PluginNovelDetailPage(
            plugin: officialPlugin,
            bookId: example.bookId,
            initialTitle: example.title,
            initialItem: example,
            detailLoader: (plugin, id) async => PluginBookDetail.fromJson({
              'bookId': id,
              'title': example.title,
            }),
            chaptersLoader: (plugin, id) async {
              if (++attempts == 1) throw StateError('UPSTREAM_ERROR');
              return const [];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无章节目录'), findsNothing);
      expect(find.textContaining('UPSTREAM_ERROR'), findsNothing);
      expect(find.byKey(const Key('detail_shelf_button')), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('暂无章节目录'), findsOneWidget);
    },
  );

  test(
    'pluginChannelToKind maps all 5 media channels to native MediaItem kinds',
    () {
      expect(pluginChannelToKind('novel'), 'book');
      expect(pluginChannelToKind('audio'), 'audio');
      expect(pluginChannelToKind('drama'), 'video');
      expect(pluginChannelToKind('motion_comic'), 'manju');
      expect(pluginChannelToKind('comic'), 'manga');
    },
  );

  testWidgets(
    'PluginSourceHomeBody renders built-in HomeMediaCard grid and degrades gracefully on sparse third-party fields',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginSourceHomeBody(
              plugin: officialPlugin,
              rankingsLoader: (_, _) async => const [],
              loader: (_, _) async => const [
                PluginDiscoverItem(
                  bookId: 'b1',
                  title: '完整元数据作品',
                  author: '作者甲',
                  category: '玄幻',
                  intro: '精彩简介',
                  latestChapter: '第100章',
                  status: 'ongoing',
                  tags: ['爽文', '热血'],
                  coverUrl: '',
                  hot: '9.4分',
                  wordCount: 1500000,
                ),
                // Sparse third-party item with almost all optional fields missing.
                PluginDiscoverItem(
                  bookId: 'b2',
                  title: '',
                  author: '',
                  category: '',
                  intro: '',
                  latestChapter: '',
                  status: '',
                  tags: [],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(HomeMediaCard), findsNWidgets(2));
      expect(find.byType(StoryCover), findsNWidgets(2));
      expect(find.text('完整元数据作品'), findsOneWidget);
      expect(find.text('未命名作品'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PluginSourceRankPage renders StoryCover rank cards with score, tags, and sparse fallback',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PluginSourceRankPage(
            plugin: officialPlugin,
            loader: (_) async => const [
              PluginRankItem(
                rank: 1,
                bookId: 'r1',
                title: '榜首作品',
                author: '大神',
                score: '9800万热度',
                category: '都市',
                intro: '简介内容',
                tags: ['都市', '逆袭'],
              ),
              PluginRankItem(
                rank: 2,
                bookId: 'r2',
                title: '极简第三方榜单项',
                author: '',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(StoryCover), findsNWidgets(2));
      expect(find.text('榜首作品'), findsOneWidget);
      expect(find.textContaining('9800万热度'), findsOneWidget);
      expect(find.text('逆袭'), findsOneWidget);
      expect(find.text('极简第三方榜单项'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PluginNovelDetailPage renders native-parity hero cover, pills, tags, and chapters',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PluginNovelDetailPage(
            plugin: officialPlugin,
            bookId: 'b1',
            initialTitle: '大奉打更人',
            detailLoader: (_, _) async => const PluginBookDetail(
              bookId: 'b1',
              title: '大奉打更人',
              author: '卖报小郎君',
              intro: '这个世界，有儒；有道；有佛。',
              category: '仙侠',
              status: 'completed',
              wordCount: 3800000,
              chapterCount: 2,
              latestChapter: '第二章',
              score: '9.6分',
              tags: ['仙侠', '探案'],
            ),
            chaptersLoader: (_, _) async => const [
              PluginChapterItem(
                chapterId: 'c1',
                title: '第一章 牢狱之灾',
                index: 0,
                volume: '',
              ),
              PluginChapterItem(
                chapterId: 'c2',
                title: '第二章 税银案',
                index: 1,
                volume: '',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(StoryCover), findsOneWidget);
      expect(find.textContaining('卖报小郎君'), findsOneWidget);
      expect(find.textContaining('完结'), findsWidgets);
      expect(find.textContaining('380万字'), findsOneWidget);
      expect(find.textContaining('9.6'), findsOneWidget);
      expect(find.text('探案'), findsOneWidget);
      expect(find.text('官方全媒体书源'), findsOneWidget);
      expect(find.text('开始阅读'), findsOneWidget);
      expect(find.text('完结 共2章'), findsOneWidget);
      expect(find.text('第一章 牢狱之灾'), findsOneWidget);
    },
  );
}
