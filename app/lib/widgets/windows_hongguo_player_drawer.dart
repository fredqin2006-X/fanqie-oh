import 'package:flutter/material.dart';

import 'video_player_chrome.dart';
import 'theme_backdrop.dart';
import 'player/playlet_comment_panel.dart';
import 'player/playlet_danmaku_settings.dart';

class WindowsHongguoPlayerDrawer extends StatefulWidget {
  const WindowsHongguoPlayerDrawer({
    super.key,
    required this.configuration,
    required this.selectedTab,
    required this.onTabSelected,
    required this.onClose,
  });
  final VideoPlayerChrome configuration;
  final int selectedTab;
  final ValueChanged<int> onTabSelected;
  final VoidCallback onClose;
  @override
  State<WindowsHongguoPlayerDrawer> createState() =>
      _WindowsHongguoPlayerDrawerState();
}

class _WindowsHongguoPlayerDrawerState
    extends State<WindowsHongguoPlayerDrawer> {
  VideoPlayerChrome get c => widget.configuration;
  late int _range = c.currentIndex ~/ 30;
  @override
  void didUpdateWidget(WindowsHongguoPlayerDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.configuration.currentIndex != c.currentIndex ||
        oldWidget.configuration.seriesId != c.seriesId) {
      _range = c.currentIndex ~/ 30;
    }
  }

  @override
  Widget build(BuildContext context) {
    final drawerCustomized =
        ThemeContainerSurface.activeSpecOf(context, 'drawer') != null;
    return Container(
      key: const Key('windows-hongguo-player-drawer'),
      width: 360,
      margin: const EdgeInsets.fromLTRB(12, 12, 16, 16),
      decoration: BoxDecoration(
        color: drawerCustomized ? Colors.transparent : const Color(0xff15161b),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xff2b2c34)),
      ),
      clipBehavior: Clip.antiAlias,
      child: ThemeContainerSurface(
        slot: 'drawer',
        surfaceColor: const Color(0xff15161b),
        borderRadius: BorderRadius.circular(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 6, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.seriesTitle.isEmpty ? c.title : c.seriesTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '收起面板',
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                c.episodeLabel.isEmpty
                    ? '共 ${c.episodes.length} 集'
                    : c.episodeLabel,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
            ),
            Row(
              children: [
                for (var i = 0; i < 3; i++)
                  Expanded(
                    child: InkWell(
                      onTap: () => widget.onTabSelected(i),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: widget.selectedTab == i
                                  ? const Color(0xffff4b3e)
                                  : const Color(0xff292a31),
                              width: widget.selectedTab == i ? 2 : 1,
                            ),
                          ),
                        ),
                        child: Text(
                          [
                            '选集',
                            c.commentCount > 0 ? '评论 ${c.commentCount}' : '评论',
                            '弹幕',
                          ][i],
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontWeight: widget.selectedTab == i
                                ? FontWeight.w700
                                : FontWeight.normal,
                            color: widget.selectedTab == i
                                ? Colors.white
                                : Colors.white54,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            Expanded(
              child: switch (widget.selectedTab) {
                1 =>
                  c.seriesId.isEmpty
                      ? const Center(
                          child: Text(
                            '评论暂不可用',
                            style: TextStyle(color: Colors.white54),
                          ),
                        )
                      : PlayletCommentPanel(
                          key: ValueKey('windows-comments-${c.seriesId}'),
                          seriesId: c.seriesId,
                          initialTotal: c.commentCount,
                          embedded: true,
                        ),
                2 => _danmaku(),
                _ => _episodes(),
              },
            ),
            // Existing actions remain available alongside the new drawer tabs.
            Padding(
              padding: const EdgeInsets.all(8),
              child: Wrap(
                spacing: 4,
                children: [
                  if (c.onOpenSeriesDetail != null)
                    TextButton(
                      onPressed: c.onOpenSeriesDetail,
                      child: const Text('作品详情'),
                    ),
                  if (c.onOpenOfflineCache != null)
                    TextButton(
                      onPressed: c.onOpenOfflineCache,
                      child: const Text('下载'),
                    ),
                  if (c.onOpenListenMode != null)
                    TextButton(
                      onPressed: c.onOpenListenMode,
                      child: const Text('听剧'),
                    ),
                  if (c.onOpenRelatedSeries != null)
                    TextButton(
                      onPressed: c.onOpenRelatedSeries,
                      child: const Text('同系列'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _episodes() => ListView(
    padding: const EdgeInsets.all(14),
    children: [
      if (c.episodes.isEmpty)
        const Padding(padding: EdgeInsets.all(20), child: Text('暂无剧集')),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var range = 0; range * 30 < c.episodes.length; range++)
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                '${range * 30 + 1}-${((range + 1) * 30).clamp(0, c.episodes.length)}',
                style: const TextStyle(fontSize: 12),
              ),
              selected: range == _range,
              selectedColor: const Color(0xff492428),
              onSelected: (_) => setState(() => _range = range),
            ),
        ],
      ),
      const SizedBox(height: 16),
      LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final columns = (constraints.maxWidth / (52 * scale)).floor().clamp(
            2,
            5,
          );
          return GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: columns,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.35,
            children: [
              for (
                var i = _range * 30;
                i < ((_range + 1) * 30).clamp(0, c.episodes.length);
                i++
              )
                FilledButton.tonal(
                  key: ValueKey('windows-player-episode-$i'),
                  style: FilledButton.styleFrom(
                    padding: EdgeInsets.zero,
                    backgroundColor: i == c.currentIndex
                        ? const Color(0xffff4b3e)
                        : const Color(0xff23242b),
                    foregroundColor:
                        c.watchedEpisodes.contains(i) && i != c.currentIndex
                        ? Colors.white38
                        : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: const BorderSide(color: Color(0xff30313a)),
                    ),
                  ),
                  onPressed: c.episodes[i].disabled
                      ? null
                      : () => c.onSelectEpisode(i),
                  child: Text(c.episodes[i].hasKnownIndex ? '${i + 1}' : '当前'),
                ),
            ],
          );
        },
      ),
    ],
  );

  Widget _danmaku() => ListView(
    padding: const EdgeInsets.all(14),
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('显示弹幕'),
        value: c.danmakuEnabled,
        onChanged: c.onToggleDanmaku == null
            ? null
            : (_) => c.onToggleDanmaku!(),
      ),
      if (c.onDanmakuSettingsChanged != null)
        PlayletDanmakuSettingsPanel(
          settings: c.danmakuSettings,
          landscape: true,
          onChanged: c.onDanmakuSettingsChanged,
        ),
      const Divider(),
      const Text(
        '当前已加载弹幕',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
      if (c.danmaku.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Text('暂无已加载弹幕', style: TextStyle(color: Colors.white54)),
        ),
      for (final entry in c.danmaku)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Text(
            '${entry.offsetMs ~/ 60000}:${((entry.offsetMs ~/ 1000) % 60).toString().padLeft(2, '0')}',
            style: const TextStyle(color: Colors.white54),
          ),
          title: Text(entry.text, style: const TextStyle(fontSize: 13)),
        ),
    ],
  );
}
