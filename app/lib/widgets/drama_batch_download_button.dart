import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../services/platform_capabilities.dart';
import 'home/home_design.dart';

bool hasDownloadableEpisodes(List<Chapter> episodes) =>
    supportsVideoPlayback &&
    hasCompleteEpisodeCatalogue(episodes) &&
    episodes.any((episode) => !episode.disabled && episode.itemId.isNotEmpty);

class DramaBatchDownloadButton extends StatelessWidget {
  const DramaBatchDownloadButton({
    super.key,
    required this.onPressed,
    this.foregroundColor,
  });

  final VoidCallback onPressed;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: foregroundColor ?? HomePalette.of(context).accentText,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      minimumSize: const Size(0, 40),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    icon: const Icon(LucideIcons.download, size: 15),
    label: const Text('批量下载', maxLines: 1),
  );
}
