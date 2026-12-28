import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/media_item.dart';

class MissingIllustrationChapters extends StatelessWidget {
  const MissingIllustrationChapters({
    super.key,
    required this.chapters,
    required this.onRetry,
  });

  final List<Chapter> chapters;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('查看缺图章节（${chapters.length}）'),
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: ListView.builder(
              shrinkWrap: true,
              primary: false,
              padding: EdgeInsets.zero,
              itemCount: chapters.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(chapters[index].title),
              ),
            ),
          ),
        ],
      ),
      OutlinedButton.icon(
        onPressed: onRetry,
        icon: const Icon(LucideIcons.download),
        label: const Text('补下载缺图'),
      ),
    ],
  );
}
