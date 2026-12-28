import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import 'comic_chrome_button.dart';

/// 漫画阅读器顶栏（AppBar actions）：阅读模式、刷新、书架、目录和设置。
///
/// 与全局 chrome 同语言：Lucide 图标 + [ComicChromeButton]（内部走
/// HomePressable）。书架的图标与状态由调用方通过 [shelfAction] 注入，
/// 这样本组件不依赖 ShelfStore。
class ComicReaderToolbar extends StatelessWidget {
  const ComicReaderToolbar({
    super.key,
    required this.pagedMode,
    required this.enabled,
    required this.onReadingMode,
    required this.onReload,
    required this.onDownload,
    required this.shelfAction,
    required this.onDirectory,
    required this.onSettings,
  });

  final bool pagedMode;
  final bool enabled;
  final VoidCallback onReadingMode;
  final VoidCallback onReload;
  final VoidCallback onDownload;
  final Widget shelfAction;
  final VoidCallback onDirectory;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 4),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ComicChromeButton(
          tooltip: '阅读模式',
          icon: pagedMode
              ? LucideIcons.book_open
              : LucideIcons.gallery_vertical,
          onPressed: enabled ? onReadingMode : null,
        ),
        ComicChromeButton(
          tooltip: '刷新章节',
          icon: LucideIcons.refresh_cw,
          onPressed: enabled ? onReload : null,
        ),
        ComicChromeButton(
          key: const ValueKey('comic_reader_download_button'),
          tooltip: '批量缓存章节',
          icon: LucideIcons.download,
          onPressed: enabled ? onDownload : null,
        ),
        shelfAction,
        ComicChromeButton(
          tooltip: '目录',
          icon: LucideIcons.list,
          onPressed: onDirectory,
        ),
        ComicChromeButton(
          tooltip: '阅读设置',
          icon: LucideIcons.settings,
          onPressed: enabled ? onSettings : null,
        ),
      ],
    ),
  );
}
