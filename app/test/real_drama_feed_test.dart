import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/channel_tab.dart';
import 'package:fqapp/models/homepage_page.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/real_drama_feed.dart';
import 'package:fqapp/pages/drama_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/real_drama_provider.dart';
import 'package:fqapp/services/drama_channel_preferences.dart';
import 'package:fqapp/widgets/real_drama_channel_view.dart';
import 'package:fqapp/widgets/windows_hongguo_home.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _rawPlayletCard({
  required String id,
  required String title,
  int contentType = 1,
  int? aiUsageType,
  int categoryId = 273,
  String categoryName = '历史古代',
  int gender = 1,
  String tagText = '爆剧',
}) {
  final schema = jsonEncode([
    {
      'category_id': categoryId,
      'name': categoryName,
      'schema':
          'dragon1967://categorySearch?categoryId=$categoryId&categoryName=$categoryName&genreType=130&gender=$gender&source=detail',
    },
  ]);
  return {
    'series_id': id,
    'series_id_str': id,
    'title': title,
    'cover': 'https://example.com/$id.jpg',
    'content_type': contentType,
    'episode_cnt': 68,
    'sub_title': '$categoryName · 68集',
    'category_schema': schema,
    'tag_info': {'text': tagText},
    if (aiUsageType != null) 'video_detail': {'ai_usage_type': aiUsageType},
  };
}

Map<String, dynamic> _realDramaEnvelope({
  required List<Map<String, dynamic>> cards,
  String selectedBoardId = kDefaultRealDramaBoardId,
  String selectedPanelId = '',
  int nextOffset = 10,
  bool hasMore = true,
  String sessionId = 'sess-real-1',
}) {
  Map<String, dynamic> boardItem(String id, String name, {bool panel = true}) =>
      {
        'selector_item_id': id,
        'show_name': name,
        'is_selected': id == selectedBoardId,
        if (panel)
          'panel_selector': {
            'inner_rows': [
              {
                'type': 'other',
                'row_name': '综合',
                'items': [
                  {
                    'selector_item_id': '',
                    'show_name': '总榜',
                    'is_selected': selectedPanelId.isEmpty,
                  },
                  {
                    'selector_item_id': 'gender_female',
                    'show_name': '女频',
                    'is_selected': selectedPanelId == 'gender_female',
                  },
                  {
                    'selector_item_id': 'gender_male',
                    'show_name': '男频',
                    'is_selected': selectedPanelId == 'gender_male',
                  },
                ],
              },
              {
                'type': 'history_background',
                'row_name': '时代背景',
                'items': [
                  {
                    'selector_item_id': 'cate_273',
                    'show_name': '历史古代',
                    'is_selected': selectedPanelId == 'cate_273',
                  },
                  {
                    'selector_item_id': 'cate_11',
                    'show_name': '乡村',
                    'is_selected': selectedPanelId == 'cate_11',
                  },
                ],
              },
            ],
          },
      };

  return {
    'code': 0,
    'data': {
      'has_more': hasMore,
      'next_offset': nextOffset,
      'session_id': sessionId,
      'cell_view': {
        'has_more': hasMore,
        'next_offset': nextOffset,
        'session_id': sessionId,
        'cell_selector': {
          'outer_row': {
            'items': [
              {
                'selector_item_id': 'playlet',
                'show_name': '短剧榜',
                'is_selected': true,
                'sub_cell_selector': {
                  'outer_row': {
                    'items': [
                      boardItem('ranklist_hot_play_sc', '热播榜'),
                      boardItem('ranklist_hot_sc', '推荐榜'),
                      boardItem('ranklist_new_rank_sc', '新剧榜'),
                      boardItem('ranklist_must_watch', '必看榜', panel: false),
                    ],
                  },
                },
              },
            ],
          },
        },
        'cell_data': [
          {'video_data': cards},
        ],
      },
    },
  };
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DramaChannelPreferences.reset();
  });

  group('MediaItem content_type == 1004 / AI detection', () {
    test('detects content_type 1004 & 1007 as manju/AI even without tags', () {
      final payload = {
        'code': 0,
        'data': {
          'cell_view': {
            'cell_data': [
              {
                'video_data': [
                  // 模拟看剧(8)流中无 ai_usage_type、无漫剧标签，仅 content_type=1004 的卡
                  {
                    'series_id': '100401',
                    'title': '无标签漫剧',
                    'cover': 'https://example.com/a.jpg',
                    'content_type': 1004,
                    'episode_cnt': 50,
                  },
                  // 模拟待播漫剧 content_type=1007
                  {
                    'series_id': '100701',
                    'title': '待播漫剧',
                    'cover': 'https://example.com/b.jpg',
                    'content_type': 1007,
                    'episode_cnt': 30,
                  },
                  // 模拟推荐(16)流中嵌套 video_detail 同时带 content_type=1004 和 ai_usage_type=1
                  {
                    'series_id': '100402',
                    'title': 'AI声明漫剧',
                    'cover': 'https://example.com/c.jpg',
                    'video_detail': {
                      'series_id': '100402',
                      'content_type': 1004,
                      'ai_usage_type': 1,
                    },
                  },
                  // 真实真人短剧 content_type=1
                  {
                    'series_id': '100101',
                    'title': '纯真人短剧',
                    'cover': 'https://example.com/d.jpg',
                    'content_type': 1,
                    'episode_cnt': 80,
                  },
                ],
              },
            ],
          },
        },
      };

      final items = parseMediaItems(payload);
      expect(items, hasLength(4));

      final unlabeled1004 = items[0];
      expect(unlabeled1004.kind, 'manju');
      expect(unlabeled1004.contentType, 1004);
      expect(unlabeled1004.aiGenerated, isFalse);
      expect(unlabeled1004.isManjuOrAi, isTrue);
      expect(unlabeled1004.isLiveActionDrama, isFalse);

      final upcoming1007 = items[1];
      expect(upcoming1007.kind, 'manju');
      expect(upcoming1007.contentType, 1007);
      expect(upcoming1007.isManjuOrAi, isTrue);
      expect(upcoming1007.isLiveActionDrama, isFalse);

      final aiNested = items[2];
      expect(aiNested.kind, 'manju');
      expect(aiNested.contentType, 1004);
      expect(aiNested.aiGenerated, isTrue);
      expect(aiNested.isManjuOrAi, isTrue);
      expect(aiNested.isLiveActionDrama, isFalse);

      final liveAction = items[3];
      expect(liveAction.kind, 'video');
      expect(liveAction.contentType, 1);
      expect(liveAction.aiGenerated, isFalse);
      expect(liveAction.isManjuOrAi, isFalse);
      expect(liveAction.isLiveActionDrama, isTrue);

      // JSON round-trip preserves contentType & aiGenerated
      final restored = MediaItemJson.fromJson(aiNested.toJson())!;
      expect(restored.contentType, 1004);
      expect(restored.aiGenerated, isTrue);
      expect(restored.isManjuOrAi, isTrue);
    });

    test('ChannelTab maps 真人剧 to kChannelRealDrama(26)', () {
      expect(ChannelTab.typeOf('真人剧'), kChannelRealDrama);
      expect(kChannelRealDrama, 26);
    });
  });

  group('parseRealDramaPage & RealDramaNotifier', () {
    test(
      'parses 3-level selector, category_schema meta, and blocks AI items',
      () {
        final envelope = _realDramaEnvelope(
          cards: [
            _rawPlayletCard(
              id: 'real-1',
              title: '真人古装剧',
              contentType: 1,
              categoryId: 273,
              categoryName: '历史古代',
              gender: 1,
            ),
            _rawPlayletCard(
              id: 'ai-leak-1',
              title: '混入1004漫剧',
              contentType: 1004,
              categoryId: 273,
              categoryName: '历史古代',
            ),
            _rawPlayletCard(
              id: 'ai-leak-2',
              title: '混入AI剧',
              contentType: 1,
              aiUsageType: 1,
              categoryId: 11,
              categoryName: '乡村',
            ),
            _rawPlayletCard(
              id: 'real-2',
              title: '真人乡村剧',
              contentType: 1,
              categoryId: 11,
              categoryName: '乡村',
              gender: 0,
            ),
          ],
        );

        final page = parseRealDramaPage(envelope, currentOffset: 0);
        expect(page.items.map((e) => e.id), ['real-1', 'real-2']);
        expect(page.items.every((e) => e.isLiveActionDrama), isTrue);
        expect(page.boards.map((b) => b.label), ['热播榜', '推荐榜', '新剧榜', '必看榜']);
        expect(page.boards.first.hasCategories, isTrue);
        expect(page.boards.last.hasCategories, isFalse);
        expect(page.nextOffset, 10);
        expect(page.hasMore, isTrue);
        expect(page.sessionId, 'sess-real-1');

        final meta1 = page.itemMeta['real-1']!;
        expect(meta1.categoryIds, contains('cate_273'));
        expect(meta1.gender, 'gender_male');

        final meta2 = page.itemMeta['real-2']!;
        expect(meta2.categoryIds, contains('cate_11'));
        expect(meta2.gender, 'gender_female');
      },
    );

    test(
      'supports board switch caching, pagination without stream break, and client category fallback',
      () async {
        final calls = <Map<String, dynamic>>[];
        final container = ProviderContainer(
          overrides: [
            realDramaProvider.overrideWith(
              () => RealDramaNotifier(
                loader:
                    ({
                      required boardId,
                      panelSelectedItem,
                      required offset,
                      sessionId,
                      required filterIds,
                    }) async {
                      calls.add({
                        'boardId': boardId,
                        'panel': panelSelectedItem,
                        'offset': offset,
                        'sessionId': sessionId,
                        'filterIds': filterIds,
                      });
                      if (boardId == 'ranklist_hot_play_sc' && offset == 0) {
                        return parseRealDramaPage(
                          _realDramaEnvelope(
                            selectedBoardId: boardId,
                            selectedPanelId:
                                '', // 模拟当前核心未转发 panel_selected_items
                            nextOffset: 10,
                            hasMore: true,
                            sessionId: 'sess-hot',
                            cards: [
                              _rawPlayletCard(
                                id: 'h1',
                                title: '热播历史1',
                                categoryId: 273,
                                categoryName: '历史古代',
                                gender: 1,
                              ),
                              _rawPlayletCard(
                                id: 'h2',
                                title: '热播乡村1',
                                categoryId: 11,
                                categoryName: '乡村',
                                gender: 0,
                              ),
                            ],
                          ),
                          currentOffset: 0,
                        );
                      }
                      if (boardId == 'ranklist_hot_play_sc' && offset == 10) {
                        return parseRealDramaPage(
                          _realDramaEnvelope(
                            selectedBoardId: boardId,
                            selectedPanelId: '',
                            nextOffset: 20,
                            hasMore: false,
                            sessionId: 'sess-hot',
                            cards: [
                              _rawPlayletCard(
                                id: 'h3',
                                title: '热播历史2',
                                categoryId: 273,
                                categoryName: '历史古代',
                                gender: 1,
                              ),
                              _rawPlayletCard(
                                id: 'h4',
                                title: '热播乡村2',
                                categoryId: 11,
                                categoryName: '乡村',
                                gender: 0,
                              ),
                            ],
                          ),
                          currentOffset: 10,
                        );
                      }
                      return parseRealDramaPage(
                        _realDramaEnvelope(
                          selectedBoardId: boardId,
                          nextOffset: 10,
                          hasMore: false,
                          sessionId: 'sess-$boardId',
                          cards: [
                            _rawPlayletCard(
                              id: 'n1',
                              title: '新剧1',
                              categoryId: 273,
                              categoryName: '历史古代',
                            ),
                          ],
                        ),
                        currentOffset: offset,
                      );
                    },
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(realDramaProvider.notifier);
        await notifier.ensureLoaded();
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'h1',
          'h2',
        ]);

        // 翻页不断流，携带 session_id + filter_ids
        await notifier.loadMore();
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'h1',
          'h2',
          'h3',
          'h4',
        ]);
        expect(calls.last['offset'], 10);
        expect(calls.last['sessionId'], 'sess-hot');
        expect(calls.last['filterIds'], containsAll(['h1', 'h2']));

        // 选择题材「历史古代」：先探测一次 panel_selected_items，发现未透传后
        // 不覆盖已有更深缓存且精准筛出 h1、h3
        await notifier.selectCategory('cate_273');
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'h1',
          'h3',
        ]);
        expect(container.read(realDramaProvider).serverFiltered, isFalse);

        // 再切换「女频」直接复用本地缓存，不重复发探测请求
        final callsBeforeGender = calls.length;
        await notifier.selectCategory('gender_female');
        expect(calls.length, callsBeforeGender);
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'h2',
          'h4',
        ]);

        // 切到「新剧榜」再切回「热播榜」，命中缓存不再重复请求
        await notifier.selectBoard('ranklist_new_rank_sc');
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'n1',
        ]);
        final callsBeforeBack = calls.length;
        await notifier.selectBoard('ranklist_hot_play_sc');
        expect(calls.length, callsBeforeBack);
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'h1',
          'h2',
          'h3',
          'h4',
        ]);
      },
    );

    test(
      'switches to server-side filtering automatically when core forwards panel_selected_items',
      () async {
        final container = ProviderContainer(
          overrides: [
            realDramaProvider.overrideWith(
              () => RealDramaNotifier(
                loader:
                    ({
                      required boardId,
                      panelSelectedItem,
                      required offset,
                      sessionId,
                      required filterIds,
                    }) async {
                      if (panelSelectedItem == 'cate_273') {
                        return parseRealDramaPage(
                          _realDramaEnvelope(
                            selectedBoardId: boardId,
                            selectedPanelId: 'cate_273',
                            hasMore: false,
                            cards: [
                              _rawPlayletCard(
                                id: 'srv-273',
                                title: '服务端历史剧',
                                categoryId: 273,
                                categoryName: '历史古代',
                              ),
                            ],
                          ),
                          currentOffset: offset,
                        );
                      }
                      return parseRealDramaPage(
                        _realDramaEnvelope(
                          selectedBoardId: boardId,
                          selectedPanelId: '',
                          hasMore: false,
                          cards: [
                            _rawPlayletCard(
                              id: 'srv-all',
                              title: '总榜剧',
                              categoryId: 11,
                              categoryName: '乡村',
                            ),
                          ],
                        ),
                        currentOffset: offset,
                      );
                    },
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(realDramaProvider.notifier);
        await notifier.ensureLoaded();
        expect(container.read(realDramaProvider).items.map((e) => e.id), [
          'srv-all',
        ]);

        await notifier.selectCategory('cate_273');
        final st = container.read(realDramaProvider);
        expect(st.serverFiltered, isTrue);
        expect(st.items.map((e) => e.id), ['srv-273']);
      },
    );
  });

  group('RealDramaChannelView & 看剧/推荐/Windows双翼 AI 识别', () {
    testWidgets('RealDramaChannelView switches boards & categories cleanly', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(412, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final opened = <MediaItem>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realDramaProvider.overrideWith(
              () => RealDramaNotifier(
                loader:
                    ({
                      required boardId,
                      panelSelectedItem,
                      required offset,
                      sessionId,
                      required filterIds,
                    }) async {
                      if (boardId == 'ranklist_hot_sc') {
                        return parseRealDramaPage(
                          _realDramaEnvelope(
                            selectedBoardId: boardId,
                            hasMore: false,
                            cards: [
                              _rawPlayletCard(
                                id: 'rec-1',
                                title: '推荐榜真人剧',
                                categoryId: 11,
                                categoryName: '乡村',
                                gender: 0,
                              ),
                            ],
                          ),
                          currentOffset: offset,
                        );
                      }
                      return parseRealDramaPage(
                        _realDramaEnvelope(
                          selectedBoardId: boardId,
                          hasMore: false,
                          cards: [
                            _rawPlayletCard(
                              id: 'hot-1',
                              title: '热播古装真人剧',
                              categoryId: 273,
                              categoryName: '历史古代',
                              gender: 1,
                            ),
                            _rawPlayletCard(
                              id: 'hot-2',
                              title: '热播乡村真人剧',
                              categoryId: 11,
                              categoryName: '乡村',
                              gender: 0,
                            ),
                          ],
                        ),
                        currentOffset: offset,
                      );
                    },
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: RealDramaChannelView(
                active: true,
                topInset: 0,
                bottomInset: 0,
                onOpenItem: opened.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('热播古装真人剧'), findsOneWidget);
      expect(find.text('热播乡村真人剧'), findsOneWidget);

      // 切换题材「历史古代」
      await tester.tap(find.byKey(const Key('real_drama_cat_cate_273')));
      await tester.pumpAndSettle();
      expect(find.text('热播古装真人剧'), findsOneWidget);
      expect(find.text('热播乡村真人剧'), findsNothing);

      // 切换榜单「推荐榜」
      await tester.tap(
        find.byKey(const Key('real_drama_board_ranklist_hot_sc')),
      );
      await tester.pumpAndSettle();
      expect(find.text('推荐榜真人剧'), findsOneWidget);

      // 点击海报回调播放
      await tester.tap(find.text('推荐榜真人剧'));
      expect(opened.single.id, 'rec-1');

      // 打开「筛选」分组抽屉并选择「历史古代」
      await tester.tap(find.byKey(const Key('real_drama_more_categories')));
      await tester.pumpAndSettle();
      expect(find.text('推荐榜 · 题材筛选'), findsOneWidget);
      await tester.tap(find.text('历史古代').last);
      await tester.pumpAndSettle();
      // 推荐榜只有乡村剧，因此出现空态并可一键「查看全部题材」重置
      expect(find.byKey(const Key('real_drama_empty')), findsOneWidget);
      await tester.tap(find.text('查看全部题材'));
      await tester.pumpAndSettle();
      expect(find.text('推荐榜真人剧'), findsOneWidget);
    });

    testWidgets('DramaPage 顶栏可切到「真人剧」频道，推荐流也能识别 1004 漫剧/AI', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dramaProvider.overrideWith(
              () => HomeNotifier(
                initialTabIndex: dramaTabIndex,
                usesLocalTabs: true,
                keepManjuInVideoFeed: true,
                homepageLoader:
                    ({
                      int tabType = 0,
                      int offset = 0,
                      String? sessionId,
                    }) async => HomepagePage(
                      nextOffset: null,
                      sessionId: null,
                      items: [
                        MediaItem(
                          id: 'rec-1004',
                          title: '推荐流无声明1004漫剧',
                          cover: '',
                          author: '',
                          badge: '',
                          ep: '45',
                          kind: 'manju',
                          contentType: 1004,
                        ),
                      ],
                    ),
              ),
            ),
            realDramaProvider.overrideWith(
              () => RealDramaNotifier(
                loader:
                    ({
                      required boardId,
                      panelSelectedItem,
                      required offset,
                      sessionId,
                      required filterIds,
                    }) async => parseRealDramaPage(
                      _realDramaEnvelope(
                        selectedBoardId: boardId,
                        hasMore: false,
                        cards: [
                          _rawPlayletCard(
                            id: 'real-top-1',
                            title: '真人剧顶栏切换验收剧',
                            categoryId: 273,
                            categoryName: '历史古代',
                          ),
                        ],
                      ),
                      currentOffset: offset,
                    ),
              ),
            ),
          ],
          child: MaterialApp(
            home: DramaPage(channelLoader: () async => ChannelTable.empty),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 推荐流识别 content_type==1004
      expect(
        find.byKey(const Key('drama_info_manju_ai_label')),
        findsOneWidget,
      );
      expect(find.text('漫剧 / AI短剧'), findsOneWidget);

      // 切到「真人剧」频道
      await tester.tap(find.text('真人剧'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('real_drama_channel_view')), findsOneWidget);
      expect(find.text('真人剧顶栏切换验收剧'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('看剧页对 content_type==1004 / aiGenerated 卡片展示 AI/漫剧识别角标，真人剧不展示', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(412, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final dramaFeedItems = [
        MediaItem(
          id: 'live-1',
          title: '纯真人剧卡片',
          cover: '',
          author: '',
          badge: '',
          ep: '60',
          kind: 'video',
          contentType: 1,
        ),
        MediaItem(
          id: 'ct1004-1',
          title: '无声明1004漫剧',
          cover: '',
          author: '',
          badge: '',
          ep: '40',
          kind: 'manju',
          contentType: 1004,
        ),
        MediaItem(
          id: 'ai-1',
          title: 'AI生成短剧',
          cover: '',
          author: '',
          badge: '',
          ep: '32',
          kind: 'manju',
          contentType: 1004,
          aiGenerated: true,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dramaProvider.overrideWith(
              () => HomeNotifier(
                initialTabIndex: dramaTabIndex,
                usesLocalTabs: true,
                keepManjuInVideoFeed: true,
                homepageLoader:
                    ({
                      int tabType = 0,
                      int offset = 0,
                      String? sessionId,
                    }) async => HomepagePage(
                      items: dramaFeedItems,
                      nextOffset: null,
                      sessionId: null,
                    ),
              ),
            ),
          ],
          child: MaterialApp(
            home: DramaPage(channelLoader: () async => ChannelTable.empty),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到「看剧」频道
      await tester.tap(find.text('看剧'));
      await tester.pumpAndSettle();

      expect(find.text('纯真人剧卡片'), findsOneWidget);
      expect(find.text('无声明1004漫剧'), findsOneWidget);
      expect(find.text('AI生成短剧'), findsOneWidget);

      expect(
        find.byKey(const ValueKey('drama_browse_ai_badge_live-1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('drama_browse_ai_badge_ct1004-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('drama_browse_ai_badge_ai-1')),
        findsOneWidget,
      );
      expect(find.text('漫剧/AI'), findsOneWidget);
      expect(find.text('AI漫剧'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });

    testWidgets('Windows 双翼：左翼真人剧剔除 content_type==1004 并自动补页，右翼识别 1004', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1280, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var dramaLoadMoreCalls = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            windowsDramaWing.overrideWith(
              () => HomeNotifier(
                initialTabIndex: dramaTabIndex,
                usesLocalTabs: true,
                keepManjuInVideoFeed: true,
                homepageLoader:
                    ({
                      int tabType = 0,
                      int offset = 0,
                      String? sessionId,
                    }) async {
                      if (offset == 0) {
                        return HomepagePage(
                          nextOffset: 10,
                          sessionId: null,
                          items: [
                            MediaItem(
                              id: 'd-live-1',
                              title: '真人剧1',
                              cover: '',
                              author: '',
                              badge: '',
                              ep: '60集',
                              kind: 'video',
                              contentType: 1,
                            ),
                            MediaItem(
                              id: 'd-1004-leak',
                              title: '漏判1004漫剧',
                              cover: '',
                              author: '',
                              badge: '',
                              ep: '40集',
                              kind: 'video',
                              contentType: 1004,
                            ),
                          ],
                        );
                      }
                      dramaLoadMoreCalls++;
                      return HomepagePage(
                        nextOffset: null,
                        sessionId: null,
                        items: [
                          MediaItem(
                            id: 'd-live-2',
                            title: '真人剧2',
                            cover: '',
                            author: '',
                            badge: '',
                            ep: '62集',
                            kind: 'video',
                            contentType: 1,
                          ),
                          MediaItem(
                            id: 'd-live-3',
                            title: '真人剧3',
                            cover: '',
                            author: '',
                            badge: '',
                            ep: '64集',
                            kind: 'video',
                            contentType: 1,
                          ),
                          MediaItem(
                            id: 'd-live-4',
                            title: '真人剧4',
                            cover: '',
                            author: '',
                            badge: '',
                            ep: '66集',
                            kind: 'video',
                            contentType: 1,
                          ),
                        ],
                      );
                    },
              ),
            ),
            windowsComicWing.overrideWith(
              () => HomeNotifier(
                initialTabIndex: HomeNotifier.tabs.indexOf('漫剧'),
                usesLocalTabs: true,
                homepageLoader:
                    ({
                      int tabType = 0,
                      int offset = 0,
                      String? sessionId,
                    }) async => HomepagePage(
                      nextOffset: null,
                      sessionId: null,
                      items: [
                        MediaItem(
                          id: 'c-1004-1',
                          title: '漫剧翼1004',
                          cover: '',
                          author: '',
                          badge: '',
                          ep: '30集',
                          kind: 'manju',
                          contentType: 1004,
                        ),
                      ],
                    ),
              ),
            ),
          ],
          child: MaterialApp(
            home: WindowsHongguoHome(
              channels: const ['推荐', '看剧', '漫剧', '真人剧', '最近', '收藏'],
              onChannel: (_) {},
              onBrowseAll: () {},
              onSearch: () {},
              onRank: () {},
              onCategory: () {},
              onOpen: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(dramaLoadMoreCalls, greaterThanOrEqualTo(1));
      expect(find.text('真人剧1'), findsOneWidget);
      expect(find.text('真人剧2'), findsOneWidget);
      expect(find.text('真人剧3'), findsOneWidget);
      expect(find.text('真人剧4'), findsOneWidget);
      expect(find.text('漏判1004漫剧'), findsNothing);
      expect(find.text('漫剧翼1004'), findsOneWidget);
    });
  });
}
