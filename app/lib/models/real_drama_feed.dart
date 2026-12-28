import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'media_item.dart';

/// 真人剧频道复用的上游短剧榜 `cell_id`（`GET /api/v1/recommend/series-feed` ->
/// `/reading/bookapi/bookmall/cell/change/v`）。
const String kRealDramaCellId = '7470092475068071998';

/// 真人剧榜单流对应的上游 `tab_type`。
const int kRealDramaTabType = 26;

/// 一级筛选：番茄 `aid=1967` 下对应纯真人短剧（`content_type == 1`）。
const String kRealDramaSelectedItem = 'playlet';

/// 默认落点榜单：热播榜（实测稳定返回 10/10 真人剧且确定性翻页）。
const String kDefaultRealDramaBoardId = 'ranklist_hot_play_sc';

/// 三级题材/频道筛选项（来自 `panel_selector.inner_rows[].items`）。
@immutable
class RealDramaCategoryOption {
  const RealDramaCategoryOption({
    required this.id,
    required this.label,
    this.groupType = '',
    this.groupName = '',
  });

  /// `selector_item_id`；空串代表「全部 / 总榜」。
  final String id;
  final String label;
  final String groupType;
  final String groupName;

  bool get isAll => id.isEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RealDramaCategoryOption &&
          id == other.id &&
          label == other.label &&
          groupType == other.groupType &&
          groupName == other.groupName;

  @override
  int get hashCode => Object.hash(id, label, groupType, groupName);
}

/// 三级筛选分组（综合 / 时代背景 / 主题情节 / 角色设定）。
@immutable
class RealDramaCategoryGroup {
  const RealDramaCategoryGroup({
    required this.type,
    required this.name,
    required this.options,
  });

  final String type;
  final String name;
  final List<RealDramaCategoryOption> options;
}

/// 二级榜单条目（来自 `sub_cell_selector.outer_row.items`）。
@immutable
class RealDramaBoard {
  const RealDramaBoard({
    required this.id,
    required this.label,
    this.subTitle = '',
    this.categoryGroups = const [],
  });

  final String id;
  final String label;
  final String subTitle;
  final List<RealDramaCategoryGroup> categoryGroups;

  bool get hasCategories =>
      categoryGroups.any((group) => group.options.isNotEmpty);

  /// 展平后的筛选项列表，确保首项始终为「全部」。
  List<RealDramaCategoryOption> get flatOptions {
    if (!hasCategories) return const [];
    final out = <RealDramaCategoryOption>[];
    final seenIds = <String>{};
    for (final group in categoryGroups) {
      for (final option in group.options) {
        if (seenIds.add(option.id)) {
          out.add(option);
        }
      }
    }
    if (!seenIds.contains('')) {
      out.insert(
        0,
        const RealDramaCategoryOption(
          id: '',
          label: '全部',
          groupType: 'other',
          groupName: '综合',
        ),
      );
    }
    return List.unmodifiable(out);
  }

  RealDramaCategoryOption? findOption(String id) {
    for (final option in flatOptions) {
      if (option.id == id) return option;
    }
    return null;
  }
}

/// 从单条真人剧原始载荷里提取的题材元数据，用于在核心尚未透传
/// `panel_selected_items` 时执行精确的本地题材筛选兜底。
@immutable
class RealDramaCategoryMeta {
  const RealDramaCategoryMeta({
    this.categoryIds = const {},
    this.categoryNames = const {},
    this.gender,
  });

  /// `cate_<id>` 集合（来自 `category_schema[].category_id`）。
  final Set<String> categoryIds;

  /// 题材名集合（来自 `category_schema[].name`、`sub_title_list`、
  /// `MediaItem.categories`）。
  final Set<String> categoryNames;

  /// `gender_female`（`gender=0`）或 `gender_male`（`gender=1`）。
  final String? gender;
}

/// 单页真人剧榜单解析结果。
@immutable
class RealDramaPageResult {
  const RealDramaPageResult({
    required this.items,
    this.itemMeta = const {},
    this.boards = const [],
    this.serverAppliedPanelId,
    this.nextOffset,
    this.hasMore = false,
    this.sessionId,
  });

  final List<MediaItem> items;
  final Map<String, RealDramaCategoryMeta> itemMeta;
  final List<RealDramaBoard> boards;

  /// 服务端 `panel_selector` 中 `is_selected == true` 的筛选项 ID；
  /// 若上游/核心尚未转发 `panel_selected_items`，该值会停在 `""`（总榜）。
  final String? serverAppliedPanelId;
  final int? nextOffset;
  final bool hasMore;
  final String? sessionId;
}

/// 首屏响应尚未到达或遇到旧 2 级选择器时的默认题材组。
const List<RealDramaCategoryGroup> kDefaultRealDramaCategoryGroups = [
  RealDramaCategoryGroup(
    type: 'other',
    name: '综合',
    options: [
      RealDramaCategoryOption(
        id: '',
        label: '全部',
        groupType: 'other',
        groupName: '综合',
      ),
      RealDramaCategoryOption(
        id: 'gender_female',
        label: '女频',
        groupType: 'other',
        groupName: '综合',
      ),
      RealDramaCategoryOption(
        id: 'gender_male',
        label: '男频',
        groupType: 'other',
        groupName: '综合',
      ),
    ],
  ),
  RealDramaCategoryGroup(
    type: 'history_background',
    name: '时代背景',
    options: [
      RealDramaCategoryOption(
        id: 'cate_273',
        label: '历史古代',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
      RealDramaCategoryOption(
        id: 'cate_308',
        label: '古装',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
      RealDramaCategoryOption(
        id: 'cate_11',
        label: '乡村',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
      RealDramaCategoryOption(
        id: 'cate_127',
        label: '职场',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
      RealDramaCategoryOption(
        id: 'cate_390',
        label: '民国',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
      RealDramaCategoryOption(
        id: 'cate_4',
        label: '校园',
        groupType: 'history_background',
        groupName: '时代背景',
      ),
    ],
  ),
  RealDramaCategoryGroup(
    type: 'theme_plot',
    name: '主题情节',
    options: [
      RealDramaCategoryOption(
        id: 'cate_261',
        label: '都市日常',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_3',
        label: '现代言情',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_316',
        label: '剧情',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_1022',
        label: '年代爱情',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_1024',
        label: '家庭伦理',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_1040',
        label: '亲情',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_439',
        label: '古风爱情',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_165',
        label: '悬疑推理',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_303',
        label: '喜剧',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_466',
        label: '闪婚',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_266',
        label: '马甲',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
      RealDramaCategoryOption(
        id: 'cate_19',
        label: '系统',
        groupType: 'theme_plot',
        groupName: '主题情节',
      ),
    ],
  ),
  RealDramaCategoryGroup(
    type: 'character_setting',
    name: '角色设定',
    options: [
      RealDramaCategoryOption(
        id: 'cate_760',
        label: '大女主',
        groupType: 'character_setting',
        groupName: '角色设定',
      ),
      RealDramaCategoryOption(
        id: 'cate_28',
        label: '萌宝',
        groupType: 'character_setting',
        groupName: '角色设定',
      ),
      RealDramaCategoryOption(
        id: 'cate_1010',
        label: '小人物',
        groupType: 'character_setting',
        groupName: '角色设定',
      ),
    ],
  ),
];

/// 实测验证过的 6 个真人短剧榜单（均在 `selected_items=playlet` 下返回纯
/// `content_type == 1` 真人剧）。
const List<RealDramaBoard> kDefaultRealDramaBoards = [
  RealDramaBoard(
    id: 'ranklist_hot_play_sc',
    label: '热播榜',
    categoryGroups: kDefaultRealDramaCategoryGroups,
  ),
  RealDramaBoard(
    id: 'ranklist_hot_sc',
    label: '推荐榜',
    categoryGroups: kDefaultRealDramaCategoryGroups,
  ),
  RealDramaBoard(
    id: 'ranklist_new_rank_sc',
    label: '新剧榜',
    categoryGroups: kDefaultRealDramaCategoryGroups,
  ),
  RealDramaBoard(
    id: 'ranklist_hot_search_sc',
    label: '热搜榜',
    categoryGroups: kDefaultRealDramaCategoryGroups,
  ),
  RealDramaBoard(id: 'ranklist_must_watch', label: '必看榜'),
  RealDramaBoard(id: 'ranklist_followed', label: '收藏榜'),
];

/// 解析 `/api/v1/recommend/series-feed`（`cell_id=7470092475068071998`,
/// `tab_type=26`, `selected_items=playlet`）响应。
RealDramaPageResult parseRealDramaPage(
  Map<String, dynamic> payload, {
  int currentOffset = 0,
}) {
  final rawItems = parseMediaItems(payload);
  // 双重防线：除上游 selected_items=playlet 外，本地再按 isLiveActionDrama
  // 剔除任何 content_type=1004/1007 或 ai_usage_type>0 条目，保证零 AI 混入。
  final liveItems = rawItems
      .where((item) => item.isLiveActionDrama)
      .toList(growable: false);

  final data = _asMap(payload['data']);
  final cellView = _asMap(data?['cell_view']);

  final metaMap = _extractCategoryMeta(cellView?['cell_data'], liveItems);
  final selectorParsed = _parsePlayletSelector(cellView?['cell_selector']);

  int? nextOffset;
  final rawNextOffset = _asInt(
    cellView?['next_offset'] ?? data?['next_offset'],
  );
  final rawHasMore = cellView?['has_more'] ?? data?['has_more'];
  final hasMore = rawHasMore is bool
      ? rawHasMore
      : (rawNextOffset != null && rawNextOffset > currentOffset);
  if (rawNextOffset != null && rawNextOffset > currentOffset && hasMore) {
    nextOffset = rawNextOffset;
  }

  final rawSession = cellView?['session_id'] ?? data?['session_id'];
  final sessionId = rawSession is String && rawSession.isNotEmpty
      ? rawSession
      : null;

  return RealDramaPageResult(
    items: liveItems,
    itemMeta: metaMap,
    boards: selectorParsed.boards,
    serverAppliedPanelId: selectorParsed.selectedPanelId,
    nextOffset: nextOffset,
    hasMore: hasMore,
    sessionId: sessionId,
  );
}

/// 判断一部真人剧是否命中指定的三级题材/男女频筛选项。
bool matchesRealDramaCategory(
  MediaItem item,
  RealDramaCategoryMeta? meta,
  RealDramaCategoryOption option,
) {
  if (option.isAll) return true;
  final id = option.id;
  if (id == 'gender_male' || id == 'gender_female') {
    return meta?.gender == id;
  }
  if (meta != null && meta.categoryIds.contains(id)) {
    return true;
  }
  final allNames = <String>{
    ...item.categories,
    if (meta != null) ...meta.categoryNames,
    if (item.badge.trim().isNotEmpty) item.badge.trim(),
  };
  if (allNames.isEmpty) return false;
  final aliases = _categoryAliases(option.label);
  for (final name in allNames) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) continue;
    for (final alias in aliases) {
      if (trimmed == alias ||
          trimmed.contains(alias) ||
          alias.contains(trimmed)) {
        return true;
      }
    }
  }
  return false;
}

Set<String> _categoryAliases(String label) {
  final trimmed = label.trim();
  if (trimmed.isEmpty) return const {};
  return switch (trimmed) {
    '古装' => const {'古装', '古风', '古风爱情', '古装仙侠'},
    '古风爱情' => const {'古风爱情', '古风', '古装'},
    '历史古代' => const {'历史古代', '历史', '古代', '古装'},
    '职场' => const {'职场', '职场婚恋'},
    '都市日常' => const {'都市日常', '都市', '都市情感'},
    '现代言情' => const {'现代言情', '现言', '都市情感', '言情'},
    '年代爱情' => const {'年代爱情', '年代', '七零', '八零'},
    '家庭伦理' => const {'家庭伦理', '家庭', '伦理', '婆媳'},
    '玄幻仙侠' => const {'玄幻仙侠', '玄幻', '仙侠'},
    '悬疑推理' => const {'悬疑推理', '悬疑', '推理'},
    '奇幻脑洞' => const {'奇幻脑洞', '奇幻', '脑洞'},
    _ => {trimmed},
  };
}

({List<RealDramaBoard> boards, String? selectedPanelId}) _parsePlayletSelector(
  dynamic rawSelector,
) {
  final selector = _asMap(rawSelector);
  if (selector == null) return (boards: const [], selectedPanelId: null);
  final outerRow = _asMap(selector['outer_row']);
  final outerItems = outerRow?['items'];
  if (outerItems is! List) return (boards: const [], selectedPanelId: null);

  Map<String, dynamic>? playletItem;
  for (final raw in outerItems) {
    final map = _asMap(raw);
    if (map == null) continue;
    if (map['selector_item_id']?.toString() == kRealDramaSelectedItem) {
      playletItem = map;
      break;
    }
  }
  if (playletItem == null) return (boards: const [], selectedPanelId: null);

  final subSelector = _asMap(playletItem['sub_cell_selector']);
  final subOuter = _asMap(subSelector?['outer_row']);
  final subItems = subOuter?['items'];
  if (subItems is! List || subItems.isEmpty) {
    return (boards: const [], selectedPanelId: null);
  }

  final boards = <RealDramaBoard>[];
  String? selectedPanelId;
  for (final raw in subItems) {
    final map = _asMap(raw);
    if (map == null) continue;
    final id = map['selector_item_id']?.toString().trim() ?? '';
    final label = map['show_name']?.toString().trim() ?? '';
    if (id.isEmpty || label.isEmpty) continue;
    final subTitle = map['sub_title']?.toString().trim() ?? '';
    final boardSelected = map['is_selected'] == true;

    final groups = <RealDramaCategoryGroup>[];
    final panel = _asMap(map['panel_selector']);
    final innerRows = panel?['inner_rows'];
    if (innerRows is List) {
      for (final rawRow in innerRows) {
        final row = _asMap(rawRow);
        if (row == null) continue;
        final rowType = row['type']?.toString().trim() ?? '';
        final rowName = row['row_name']?.toString().trim() ?? '';
        final rowItems = row['items'];
        if (rowItems is! List) continue;
        final options = <RealDramaCategoryOption>[];
        for (final rawOpt in rowItems) {
          final opt = _asMap(rawOpt);
          if (opt == null) continue;
          final optId = opt['selector_item_id']?.toString().trim() ?? '';
          final rawName = opt['show_name']?.toString().trim() ?? '';
          final optLabel = optId.isEmpty && (rawName.isEmpty || rawName == '总榜')
              ? '全部'
              : rawName;
          if (optLabel.isEmpty) continue;
          if (boardSelected && opt['is_selected'] == true) {
            selectedPanelId = optId;
          }
          options.add(
            RealDramaCategoryOption(
              id: optId,
              label: optLabel,
              groupType: rowType,
              groupName: rowName,
            ),
          );
        }
        if (options.isNotEmpty) {
          groups.add(
            RealDramaCategoryGroup(
              type: rowType,
              name: rowName,
              options: List.unmodifiable(options),
            ),
          );
        }
      }
    }
    boards.add(
      RealDramaBoard(
        id: id,
        label: label,
        subTitle: subTitle,
        categoryGroups: List.unmodifiable(groups),
      ),
    );
  }
  return (boards: List.unmodifiable(boards), selectedPanelId: selectedPanelId);
}

Map<String, RealDramaCategoryMeta> _extractCategoryMeta(
  dynamic rawCellData,
  List<MediaItem> parsedItems,
) {
  final out = <String, RealDramaCategoryMeta>{};
  final rawById = <String, Map<String, dynamic>>{};

  void collectRaw(dynamic node, [int depth = 0]) {
    if (depth > 8 || node == null) return;
    if (node is List) {
      for (final child in node) {
        collectRaw(child, depth + 1);
      }
      return;
    }
    if (node is! Map) return;
    final map = Map<String, dynamic>.from(node);
    final vd = map['video_data'];
    if (vd is List) {
      for (final entry in vd) {
        if (entry is Map) {
          final itemMap = Map<String, dynamic>.from(entry);
          final id = _firstNonEmpty(itemMap, const [
            'series_id_str',
            'series_id',
            'book_id',
            'vid',
            'id',
          ]);
          if (id != null) rawById[id] = itemMap;
        }
      }
    }
    if (map['cell_data'] != null) collectRaw(map['cell_data'], depth + 1);
  }

  collectRaw(rawCellData);

  for (final item in parsedItems) {
    final raw =
        rawById[item.id] ??
        (item.seriesId != null ? rawById[item.seriesId!] : null);
    final ids = <String>{};
    final names = <String>{...item.categories};
    String? gender;

    if (raw != null) {
      final schema = raw['category_schema'];
      if (schema is String && schema.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(schema);
          if (decoded is List) {
            for (final entry in decoded) {
              if (entry is! Map) continue;
              final cid = _asInt(entry['category_id']);
              if (cid != null && cid > 0) ids.add('cate_$cid');
              final name = entry['name']?.toString().trim() ?? '';
              if (name.isNotEmpty) names.add(name);
              final url = entry['schema']?.toString() ?? '';
              if (gender == null && url.isNotEmpty) {
                final uri = Uri.tryParse(url);
                final g = uri?.queryParameters['gender'];
                if (g == '0') gender = 'gender_female';
                if (g == '1') gender = 'gender_male';
              }
            }
          }
        } catch (_) {
          // 忽略非标准 JSON，保留已从 MediaItem.categories 提取到的分类名。
        }
      }
      final subList = raw['sub_title_list'];
      if (subList is List && subList.isNotEmpty) {
        final first = subList.first;
        if (first is Map) {
          final content = first['content']?.toString().trim() ?? '';
          if (content.isNotEmpty) names.add(content);
        }
      }
    }

    out[item.id] = RealDramaCategoryMeta(
      categoryIds: Set.unmodifiable(ids),
      categoryNames: Set.unmodifiable(names),
      gender: gender,
    );
  }
  return Map.unmodifiable(out);
}

Map<String, dynamic>? _asMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

String? _firstNonEmpty(Map<String, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key]?.toString().trim();
    if (value != null && value.isNotEmpty && value != '0') return value;
  }
  return null;
}
