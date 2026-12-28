import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../pages/cached_book_reader.dart';
import '../../pages/detail_page.dart';
import '../../services/audio_time_format.dart';
import '../../services/connectivity_status.dart';
import '../../services/drama_feature_preferences.dart';
import '../../services/imported_book_store.dart';
import '../../services/legado_reader_bridge.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';
import '../../services/reading_progress.dart';
import '../../services/rss_reader_bridge.dart';
import '../home/home_design.dart';
import '../home/home_media_card.dart';
import '../settings/settings_widgets.dart';
import 'recent_feature.dart';

MediaItem mineHistoryItem(Map<String, dynamic> entry) => MediaItem(
  id: historyContentId(entry),
  title: entry['title']?.toString() ?? '未知作品',
  cover: entry['cover']?.toString() ?? '',
  author: entry['author']?.toString() ?? '',
  badge: '',
  ep: entry['ep']?.toString() ?? '',
  kind: entry['kind']?.toString() ?? 'book',
  source: historySource(entry),
  seriesId: entry['seriesId']?.toString(),
  episodeId: entry['episodeId']?.toString(),
);

enum _Filter {
  all('全部'),
  book('小说'),
  video('短剧'),
  manga('漫画'),
  audio('听书');

  const _Filter(this.label);
  final String label;

  bool accepts(Map<String, dynamic> entry) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (!DramaFeaturePreferences.allowsKind(kind)) return false;
    return this == all || (this == video ? isVideoKind(kind) : name == kind);
  }
}

/// The store already orders history by last use and de-duplicates by source,
/// media kind and content ID. Keep quick swipes in history, outside the preview.
bool _previewable(Map<String, dynamic> entry) =>
    entry['quickPreview'] != true && _Filter.all.accepts(entry);

class MineRecentActivity extends StatefulWidget {
  const MineRecentActivity({super.key, required this.history});
  final List<Map<String, dynamic>> history;

  @override
  State<MineRecentActivity> createState() => _MineRecentActivityState();
}

class _MineRecentActivityState extends State<MineRecentActivity> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    if (!widget.history.any(_Filter.all.accepts)) {
      return const SizedBox.shrink();
    }
    final palette = HomePalette.of(context);
    final filter = _visibleFilter(_filter);
    final rows = widget.history
        .where(_previewable)
        .where(filter.accepts)
        .take(3)
        .toList(growable: false);
    final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
    final inset = palette.isClassic && !palette.isMinimal ? 16.0 : 0.0;
    return Padding(
      key: const Key('mine-recent'),
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _Filters(
                  selected: filter,
                  preview: true,
                  onSelect: (value) => setState(() => _filter = value),
                ),
              ),
              TextButton(
                key: const Key('mine-recent-all'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => _AllRecent(initial: filter),
                  ),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: palette.muted,
                  padding: const EdgeInsets.only(left: 8),
                  minimumSize: const Size(44, 44),
                ),
                child: largeType
                    ? const Tooltip(
                        message: '查看全部',
                        child: Icon(Icons.history_rounded, size: 22),
                      )
                    : const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('查看全部', style: TextStyle(fontSize: 12)),
                          Icon(LucideIcons.chevron_right, size: 14),
                        ],
                      ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SurfacePanel(
            radius: 16,
            ink: true,
            child: rows.isEmpty
                ? _NoRecords(preview: widget.history.any(filter.accepts))
                : Column(
                    children: [
                      for (final (index, entry) in rows.indexed) ...[
                        if (index != 0)
                          Divider(
                            indent: 62,
                            endIndent: 14,
                            height: 1,
                            thickness: .6,
                            color: palette.line,
                          ),
                        _RecentRow(
                          entry: entry,
                          featured: index == 0,
                          preview: true,
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

_Filter _visibleFilter(_Filter filter) =>
    !DramaFeaturePreferences.visible && filter == _Filter.video
    ? _Filter.all
    : filter;

class _AllRecent extends StatefulWidget {
  const _AllRecent({required this.initial});
  final _Filter initial;

  @override
  State<_AllRecent> createState() => _AllRecentState();
}

class _AllRecentState extends State<_AllRecent> {
  late _Filter _filter = widget.initial;

  @override
  Widget build(BuildContext context) {
    final store = LibraryStore.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('最近使用')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListenableBuilder(
              listenable: Listenable.merge([
                store.historyListenable,
                DramaFeaturePreferences.instance.enabled,
              ]),
              builder: (context, _) {
                final filter = _visibleFilter(_filter);
                final records = store
                    .historySnapshot()
                    .where(filter.accepts)
                    .toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _Filters(
                        selected: filter,
                        onSelect: (value) => setState(() => _filter = value),
                      ),
                    ),
                    Expanded(
                      child: records.isEmpty
                          ? const Center(child: _NoRecords())
                          : ListView.builder(
                              key: ValueKey(filter),
                              padding: const EdgeInsets.all(16),
                              itemCount: records.length,
                              itemBuilder: (_, i) =>
                                  _RecentRow(entry: records[i]),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _NoRecords extends StatelessWidget {
  const _NoRecords({this.preview = false});
  final bool preview;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 18),
    child: Text(
      preview ? '短暂浏览的记录可在「查看全部」中找到' : '暂无使用记录',
      textAlign: TextAlign.center,
      style: TextStyle(color: HomePalette.of(context).muted),
    ),
  );
}

class _Filters extends StatelessWidget {
  const _Filters({
    required this.selected,
    required this.onSelect,
    this.preview = false,
  });

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final filter in _Filter.values)
            if (filter != _Filter.video || DramaFeaturePreferences.visible)
              Semantics(
                selected: filter == selected,
                button: true,
                child: InkWell(
                  key: ValueKey('mine-recent-${filter.name}-filter'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onSelect(filter),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: 44,
                      minWidth: 44,
                    ),
                    child: Padding(
                      padding: filter == _Filter.all
                          ? const EdgeInsets.only(right: 9)
                          : const EdgeInsets.symmetric(horizontal: 7),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 9),
                          Text(
                            preview && filter == _Filter.all
                                ? '最近'
                                : filter.label,
                            style: TextStyle(
                              color: filter == selected
                                  ? palette.ink
                                  : palette.muted,
                              fontWeight: filter == selected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              fontSize: 15,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            width: 18,
                            height: 3,
                            decoration: BoxDecoration(
                              color: filter == selected
                                  ? (palette.eink || palette.custom != null
                                        ? palette.accentFill
                                        : palette.dark
                                        ? const Color(0xffdcb68d)
                                        : const Color(0xff926843))
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    required this.entry,
    this.featured = false,
    this.preview = false,
  });
  final bool featured;
  final bool preview;
  final Map<String, dynamic> entry;

  Future<void> _remove(BuildContext context, MediaItem item) async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除这条历史记录？',
      message: '将删除《${item.title}》的本地进度，保留书架和缓存。',
      destructive: true,
      confirmLabel: '删除',
    );
    if (!confirmed || !context.mounted) return;
    try {
      await LibraryStore.instance.removeHistoryEntry(
        item.id,
        item.kind,
        source: item.source,
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('删除失败，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = mineHistoryItem(entry);
    final palette = HomePalette.of(context);
    final video = isVideoKind(item.kind);
    final audio = item.kind == 'audio';
    final verb = video
        ? '继续观看'
        : audio
        ? '继续收听'
        : '继续阅读';
    final progress = computeReadingProgress(kind: item.kind, history: entry);
    final position = (entry['position'] as num?)?.toInt() ?? 0;
    final chapter =
        (entry['lastChapterTitle'] ?? entry['chapterTitle'])?.toString() ?? '';
    final meta = [
      if (chapter.isNotEmpty && !video)
        chapter
      else if (progress.episode != null)
        '第${progress.episode! + 1}${progress.unit}',
      if ((video || audio) && position > 0)
        formatAudioTime(Duration(seconds: position)),
    ].join(' · ');
    final time = (entry['time'] as num?)?.toInt() ?? 0;
    final since = time > 0 ? _since(time) : '';
    final kind = homeKindLabel(item.kind);
    final compact = MediaQuery.textScalerOf(context).scale(14) > 18;
    final accent = palette.eink || palette.custom != null
        ? palette.accentText
        : palette.dark
        ? const Color(0xffdcb68d)
        : const Color(0xff886039);
    final secondary = TextStyle(
      fontSize: 12,
      color: palette.muted,
      height: 1.35,
    );
    return Semantics(
      button: true,
      hint: '点按$verb，长按删除记录',
      child: InkWell(
        key: featured ? const Key('mine-recent-featured') : null,
        onTap: () => _resume(context, item),
        onLongPress: () => _remove(context, item),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: preview ? 15 : 0,
            vertical: 10,
          ),
          child: Row(
            children: [
              RecentCover(item: item),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.3,
                        color: palette.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        if (!compact && meta.isNotEmpty)
                          Text('$kind · ', style: secondary),
                        Expanded(
                          child: Text(
                            meta.isEmpty ? kind : meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: secondary,
                          ),
                        ),
                      ],
                    ),
                    if (compact)
                      Wrap(
                        spacing: 8,
                        children: [
                          if (featured)
                            Text(
                              verb,
                              style: secondary.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          else if (meta.isNotEmpty)
                            Text(kind, style: secondary),
                          if (since.isNotEmpty) Text(since, style: secondary),
                        ],
                      ),
                  ],
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (featured)
                      Text(
                        verb,
                        style: TextStyle(
                          fontSize: 13,
                          color: accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (since.isNotEmpty) ...[
                      if (featured) const SizedBox(height: 4),
                      Text(since, style: secondary),
                    ],
                  ],
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                LucideIcons.chevron_right,
                size: 15,
                color: featured ? accent : palette.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _since(int time) {
  final date = DateTime.fromMillisecondsSinceEpoch(time);
  final elapsed = DateTime.now().difference(date);
  if (elapsed.inMinutes < 1) return '刚刚';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes}分钟前';
  if (elapsed.inHours < 24) return '${elapsed.inHours}小时前';
  return '${date.month}月${date.day}日';
}

Future<void> _resume(BuildContext context, MediaItem item) async {
  if (await RssReaderBridge.openFromShelfOrHistory(context, item) ||
      !context.mounted) {
    return;
  }
  if (!ImportedBookStore.isLocalBookId(item.id) &&
      !LegadoReaderBridge.isLegadoItem(item)) {
    final offline =
        item.kind == 'manga' && !(await currentConnectivity()).online;
    if (!context.mounted) return;
    if (await openRecentBook(context, item, offlineOnly: offline) ||
        !context.mounted) {
      return;
    }
  }
  if (ModalRoute.isCurrentOf(context) == false) return;
  await openBookDetail(context, item, resume: true);
}
