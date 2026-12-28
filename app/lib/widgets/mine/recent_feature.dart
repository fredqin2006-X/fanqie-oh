import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../home/home_design.dart';
import '../home/home_media_card.dart';

/// Keep cover proportions consistent even for an imported work with no image.
class RecentCover extends StatelessWidget {
  const RecentCover({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: SizedBox(
          width: 35,
          height: 48,
          child: item.cover.isNotEmpty || palette.eink
              ? StoryCover(item: item, cacheWidth: 112)
              : _PrintedTitle(item: item),
        ),
      ),
    );
  }
}

class _PrintedTitle extends StatelessWidget {
  const _PrintedTitle({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final (paper, ink) = switch (item.kind) {
      'audio' => (const Color(0xffdbe8de), const Color(0xff3e6756)),
      'manga' => (const Color(0xffe9e2ef), const Color(0xff6c587e)),
      'book' => (const Color(0xfff2e5ce), const Color(0xff805935)),
      _ => (const Color(0xffdce5ef), const Color(0xff455875)),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: paper,
        border: Border(
          left: BorderSide(color: ink.withValues(alpha: .22), width: 3),
        ),
      ),
      child: Center(
        child: Text(
          item.title.characters.take(4).join('\n'),
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            fontSize: 9,
            height: 1.1,
            color: ink,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
