part of 'library_page.dart';

/// 书架 / 浏览历史 / 收藏行共用的展示模型与历史字段读取。
///
/// 实现 [ShelfProjectable]，排序 / 阅读状态 / 来源筛选由
/// [ShelfProjection] 统一完成；[contentKey] 与 `ShelfStore.keyOf`、
/// 分组 assignment、立体书架 identity 同源（design §1.3 #5）。
class _ShelfEntry implements ShelfProjectable {
  final MediaItem item;

  /// 历史 / 删除 API 用的内容标识（`kind:contentId` 的 contentId 部分）：
  /// 历史条目取存储记录的 `contentId ?? id`（与 LibraryStore 的
  /// _historyIdentity 一致），书架条目取 `seriesId ?? id`。
  @override
  final String contentId;

  /// Last read time in milliseconds; null when the work has no history yet.
  @override
  final int? readTime;

  /// 加入书架时间，仅书架条目有值。
  @override
  final int addedAt;
  @override
  final int? pinnedAt;
  @override
  final String note;
  final Set<String> editedFields;
  final double? progress;
  final int? episode;
  final int? percent;
  @override
  final bool finished;
  final bool isPdf;

  /// 目录总章数。旧历史没有这个字段（null），书架回退到百分比显示。
  final int? chapterCount;
  final int? latestChapterCount;
  final int? fallbackEpCount;
  final bool importedResume;

  /// 番茄历史导入标记（fqapp 专有行为，tile meta 显示「番茄导入」）。
  final bool fanqieImported;

  /// 离线缓存扫描命中（仅番茄小说）。
  final bool cached;

  /// 历史条目的身份以 `LibraryStore._historyIdentity`（contentId ?? id）为准；
  /// 书架条目直接由 [MediaItem] 推导。两者在短剧 seriesId 与 contentId
  /// 不一致时可能不同，历史侧必须与历史索引保持同一把键。
  final String? contentKeyOverride;

  const _ShelfEntry({
    required this.item,
    required this.contentId,
    required this.addedAt,
    this.pinnedAt,
    this.note = '',
    this.editedFields = const <String>{},
    this.readTime,
    this.progress,
    this.episode,
    this.percent,
    this.finished = false,
    this.isPdf = false,
    this.chapterCount,
    this.latestChapterCount,
    this.fallbackEpCount,
    this.importedResume = false,
    this.fanqieImported = false,
    this.cached = false,
    this.contentKeyOverride,
  });

  factory _ShelfEntry.fromRecord(
    ShelfRecord record,
    Map<String, dynamic>? history, {
    int? latestChapterCount,
    bool cached = false,
  }) {
    final chapterCount = _chapterCountOf(history);
    final knownTotal = _preferredTotal(chapterCount, latestChapterCount);
    final epTotal = parseTotalUnitCount(record.item.ep);
    final snapshot = computeReadingProgress(
      kind: record.item.kind,
      history: history,
      totalUnits: knownTotal,
      fallbackEpTotal: epTotal,
    );
    return _ShelfEntry(
      item: record.item,
      contentId: record.item.seriesId ?? record.item.id,
      addedAt: record.addedAt.millisecondsSinceEpoch,
      pinnedAt: record.pinnedAt,
      note: record.note,
      editedFields: record.editedFields,
      readTime: _timeOf(history),
      progress: snapshot.wholeFraction != null && snapshot.wholeFraction! > 0
          ? snapshot.wholeFraction
          : null,
      episode: snapshot.episode,
      percent: snapshot.percent,
      finished: snapshot.finished,
      isPdf: snapshot.isPdf,
      chapterCount: chapterCount,
      latestChapterCount: latestChapterCount,
      fallbackEpCount: knownTotal == null ? snapshot.total : null,
      importedResume:
          record.item.kind == 'book' &&
          history?['fanqieImported'] == true &&
          history?['chapterId'] != null,
      fanqieImported: history?['fanqieImported'] == true,
      cached: cached,
    );
  }

  factory _ShelfEntry.fromHistory(Map<String, dynamic> history) {
    final item = MediaItem(
      id: historyContentId(history),
      title: history['title']?.toString() ?? '未知作品',
      cover: history['cover']?.toString() ?? '',
      author: history['author']?.toString() ?? '',
      badge: '',
      ep: history['ep']?.toString() ?? '',
      kind: history['kind']?.toString() ?? 'book',
      source: historySource(history),
      seriesId: history['seriesId']?.toString(),
      episodeId: history['episodeId']?.toString(),
    );
    final chapterCount = _chapterCountOf(history);
    final epTotal = parseTotalUnitCount(item.ep);
    final snapshot = computeReadingProgress(
      kind: item.kind,
      history: history,
      totalUnits: chapterCount,
      fallbackEpTotal: epTotal,
    );
    return _ShelfEntry(
      item: item,
      contentId: historyContentId(history),
      addedAt: 0,
      readTime: _timeOf(history),
      progress: snapshot.wholeFraction != null && snapshot.wholeFraction! > 0
          ? snapshot.wholeFraction
          : null,
      episode: snapshot.episode,
      percent: snapshot.percent,
      finished: snapshot.finished,
      isPdf: snapshot.isPdf,
      chapterCount: chapterCount,
      fallbackEpCount: chapterCount == null ? snapshot.total : null,
      importedResume:
          item.kind == 'book' &&
          history['fanqieImported'] == true &&
          history['chapterId'] != null,
      fanqieImported: history['fanqieImported'] == true,
      contentKeyOverride: ShelfIdentity.contentKeyFor(
        item.kind,
        historyContentId(history),
        source: item.source,
      ),
    );
  }

  /// 源限定身份键：番茄 `book:123`，书旗 `shuqi/book:123`。
  @override
  String get contentKey =>
      contentKeyOverride ?? ShelfIdentity.contentKeyOf(item);

  /// 行 / 选中 / 立体书架共用的稳定键。
  String get selectionKey => contentKey;

  @override
  String get kind => item.kind;

  @override
  String get source => item.source;

  @override
  String get title => item.title;

  @override
  String get author => item.author;

  @override
  String get intro => item.intro;

  @override
  List<String> get categories => item.categories;

  bool get pinned => pinnedAt != null && pinnedAt! > 0;

  ShelfRecord toShelfRecord() => ShelfRecord(
    item: item,
    addedAt: DateTime.fromMillisecondsSinceEpoch(addedAt),
    pinnedAt: pinnedAt,
    note: note,
    editedFields: editedFields,
  );

  bool get isLocal => ImportedBookStore.isLocalBookId(item.id);

  String get _unit => progressUnitFor(item.kind, isPdf: isPdf);

  /// 新增章节优先显示「更新」，其余情况显示真实进度。
  ///
  /// 读/看/听完时不再显示 100%，让「已读完/已看完/已听完」只由 [readingText] 表达一次。
  String? get badgeText {
    if (_hasUpdate) return '更新';
    if (finished) return null;
    final total = _totalChapterCount;
    final chapter = episode;
    // 有总章/集数时用序号，用户能看出「还剩多少」。
    if (total != null && chapter != null && chapter >= 0) {
      return '${(chapter + 1).clamp(1, total)}/$total';
    }
    final pct = percent;
    if (pct == null || pct <= 0) return null;
    return '$pct%';
  }

  /// 宫格副信息 / 列表进度行。
  ///
  /// 有总章/集数时按频道显示单位与动词：“第12集 · 共84集” / “共84集·已看完”；
  /// 旧历史没有总数时，整本类（小说/漫画）回退到整本百分比，单集类（短剧/漫剧/听书）
  /// 不把单集内进度误当全剧百分比展示。
  String? get readingText {
    final total = _totalChapterCount;
    final chapter = episode;
    final unit = _unit;
    if (total != null && chapter != null && chapter >= 0) {
      if (finished) return '共$total$unit·${finishedLabelFor(item.kind)}';
      return '${_hasUpdate ? '更新 · ' : ''}第${(chapter + 1).clamp(1, total)}$unit · 共$total$unit';
    }
    final parts = <String>[];
    if (chapter != null && chapter >= 0) parts.add('第${chapter + 1}$unit');
    final pct = percent;
    if (pct != null && pct > 0) {
      parts.add('$pct%');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  bool get _hasUpdate =>
      chapterCount != null &&
      latestChapterCount != null &&
      latestChapterCount! > chapterCount!;

  int? get _totalChapterCount =>
      _preferredTotal(chapterCount, latestChapterCount) ?? fallbackEpCount;

  String? get metaText {
    if (item.kind == 'book' &&
        item.source != ShelfIdentity.fanqie &&
        item.source != shuqiSourceId) {
      final author = item.author.trim();
      final source = _sourceLabel;
      return author.isEmpty ? source : '$author · $source';
    }
    if (item.author.trim().isNotEmpty) return item.author.trim();
    final relative = _relativeTime(readTime);
    if (relative != null) return relative;
    return bookshelfKindLabel(item.kind);
  }

  String get _sourceLabel {
    if (PluginManager.instance.usesCore(item.source)) return '番茄';
    if (item.source.startsWith('legado_')) {
      return LegadoSourceStore.instance
              .findByKey(item.source)
              ?.bookSourceName ??
          'Legado';
    }
    final plugin = PluginManager.instance.findById(item.source);
    if (plugin != null) {
      return plugin.isOfficial ? '${plugin.name} · 官方' : plugin.name;
    }
    // Keep a removed or unavailable plugin identifiable instead of collapsing
    // its shelf badge to the same generic label as every other source.
    return item.source;
  }

  String? get infoText =>
      readingText ?? _relativeTime(readTime) ?? bookshelfKindLabel(item.kind);

  String? get subtitleText => item.author.trim().isEmpty
      ? bookshelfKindLabel(item.kind)
      : item.author.trim();

  /// 立体书架行模型：整书进度直接透传，不在这里重算。
  ArchiveShelfEntry toArchive() => ArchiveShelfEntry(
    item: item,
    read: readTime != null,
    finished: finished,
    fraction: progress,
    chapterLabel: readingText,
    totalChapters: _totalChapterCount,
    sourceLabel: archiveSourceLabel(
      item,
      local: isLocal,
      sourceLabel: _sourceLabel,
    ),
    local: isLocal,
    cached: cached,
    updated: _hasUpdate,
    pinned: pinned,
  );
}

int? _preferredTotal(int? chapterCount, int? latestChapterCount) =>
    chapterCount != null &&
        (latestChapterCount == null || latestChapterCount < chapterCount)
    ? chapterCount
    : latestChapterCount;

/// 目录总章数，用于区分「读到末尾」与「全书读完」（issue #110）。
int? _chapterCountOf(Map<String, dynamic>? history) {
  final value = history?['chapterCount'];
  return value is num && value > 0 ? value.toInt() : null;
}

int? _timeOf(Map<String, dynamic>? history) {
  final value = history?['time'];
  return value is num && value > 0 ? value.toInt() : null;
}

String? _relativeTime(int? time) {
  if (time == null) return null;
  final date = DateTime.fromMillisecondsSinceEpoch(time);
  final difference = DateTime.now().difference(date);
  if (difference.isNegative || difference.inMinutes < 1) return '刚刚';
  if (difference.inHours < 1) return '${difference.inMinutes}分钟前';
  if (difference.inDays < 1) return '${difference.inHours}小时前';
  if (difference.inDays < 7) return '${difference.inDays}天前';
  return '${date.month}月${date.day}日';
}
