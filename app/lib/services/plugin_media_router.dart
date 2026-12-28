import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../pages/audio_page.dart';
import '../pages/comic_reader_page.dart';
import '../pages/player_page.dart';
import '../pages/plugin_novel_pages.dart';
import 'comic_downloads.dart';
import 'drama_feature_preferences.dart';
import 'plugin_manager.dart';

/// 插件的混合结果没有 kind。分类常是题材，媒介类型可能在任意一个标签中。
bool allowsPluginMedia(String category, List<String> tags) =>
    DramaFeaturePreferences.visible ||
    (!DramaFeaturePreferences.isDramaLabel(category) &&
        !tags.any(DramaFeaturePreferences.isDramaLabel));

List<PluginDiscoverItem> visiblePluginItems(List<PluginDiscoverItem> items) {
  if (DramaFeaturePreferences.visible) return items;
  return items
      .where((item) => allowsPluginMedia(item.category, item.tags))
      .toList(growable: false);
}

List<PluginRankItem> visiblePluginRanks(List<PluginRankItem> items) {
  if (DramaFeaturePreferences.visible) return items;
  return items
      .where((item) => allowsPluginMedia(item.category, item.tags))
      .toList(growable: false);
}

/// Maps plugin media channel IDs to the app's native [MediaItem.kind] values.
String pluginChannelToKind(String channelId) => switch (channelId) {
  'audio' => 'audio',
  'drama' || 'short_drama' => 'video',
  'motion_comic' => 'manju',
  'comic' => 'manga',
  _ => 'book',
};

/// Maps the app's native [MediaItem.kind] values back to plugin media channels.
String kindToPluginChannel(String kind) => switch (kind) {
  'audio' => 'audio',
  'video' => 'drama',
  'manju' => 'motion_comic',
  'manga' => 'comic',
  _ => 'novel',
};

/// Direct player & detail routing for WASM book source plugin cards:
/// - `audio` -> [AudioPage]
/// - `drama` / `motion_comic` -> [PlayerPage] (`video` / `manju`, `shortSeries: true`)
/// - `comic` -> [ComicReaderPage]
/// - `novel` (or fallback when media chapters unavailable) -> [PluginNovelDetailPage]
Future<void> openPluginMediaCard(
  BuildContext context, {
  required InstalledPlugin plugin,
  required PluginDiscoverItem item,
  required String channelId,
}) async {
  final kind = pluginChannelToKind(channelId);
  bool canOpen() =>
      DramaFeaturePreferences.allowsKind(kind) &&
      allowsPluginMedia(item.category, item.tags);
  if (!canOpen()) return;
  final media = item.toMediaItem(kind: kind, source: plugin.id);

  // Novel channel opens the polished plugin detail page (which leads into ReaderPage).
  if (kind == 'book') {
    if (!plugin.supportsDetail) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('当前书源「${plugin.name}」未声明「详情」能力')));
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PluginNovelDetailPage(
          plugin: plugin,
          bookId: item.bookId,
          initialTitle: item.title,
          initialItem: item,
          channelId: channelId,
        ),
      ),
    );
    return;
  }

  // Audio / Drama / Motion Comic / Comic -> load directory/episodes and route
  // directly into the corresponding native player!
  List<Chapter> chapters = const [];
  var dialogShown = false;
  if (context.mounted) {
    dialogShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
  }

  try {
    if (plugin.supportsChapters) {
      try {
        final raw = await PluginManager.instance.chapters(plugin, item.bookId);
        chapters = raw
            .map(
              (c) => Chapter(
                itemId: c.chapterId,
                title: c.title,
                volumeName: c.volume,
              ),
            )
            .toList(growable: false);
      } catch (_) {
        // Keep empty and fall back gracefully below; never call direct Fanqie APIs.
      }
    }
  } finally {
    if (dialogShown && context.mounted && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
  }

  if (!context.mounted || !canOpen()) return;

  // If no episodes/chapters could be loaded, gracefully degrade to detail page
  // (or show a clear message) instead of crashing or opening an empty player.
  if (chapters.isEmpty) {
    if (plugin.supportsDetail) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => PluginNovelDetailPage(
            plugin: plugin,
            bookId: item.bookId,
            initialTitle: item.title,
            initialItem: item,
            channelId: channelId,
          ),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('未能从「${plugin.name}」获取到「${item.title}」的播放目录')),
    );
    return;
  }

  final Widget playerPage = switch (kind) {
    'audio' => AudioPage(
      bookId: item.bookId,
      title: media.title,
      cover: media.cover,
      chapters: chapters,
      startIndex: 0,
      resumeSession: false,
    ),
    'video' || 'manju' => PlayerPage(
      bookId: item.bookId,
      kind: kind,
      title: media.title,
      cover: media.cover,
      eps: chapters,
      startIndex: 0,
      shortSeries: true,
    ),
    'manga' => ComicReaderPage(
      bookId: item.bookId,
      title: media.title,
      cover: media.cover,
      chapters: chapters,
      startIndex: 0,
      shelfItem: media,
      downloads: ComicDownloads.instance,
    ),
    _ => PluginNovelDetailPage(
      plugin: plugin,
      bookId: item.bookId,
      initialTitle: item.title,
      initialItem: item,
      channelId: channelId,
    ),
  };

  await Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => playerPage),
  );
}
