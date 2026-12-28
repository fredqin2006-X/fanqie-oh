// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_library_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/rss_subscriptions_page.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../settings/settings_widgets.dart';

/// 手机「我的」的主要工具入口。
///
/// 复用桌面入口相同的路由，进入统一离线缓存清单。
class ClassicMinePrimaryTools extends StatelessWidget {
  const ClassicMinePrimaryTools({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 18, homeGutter, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 5, bottom: 8),
            child: Text(
              '常用工具',
              style: TextStyle(
                color: palette.muted,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          SettingsGroupCard(
            indent: 16,
            children: [
              ClassicMineEntryRow(
                icon: LucideIcons.hard_drive_download,
                label: '离线缓存',
                onTap: () => _showCacheChoices(context),
              ),
              ClassicMineEntryRow(
                icon: LucideIcons.archive_restore,
                label: '备份与导入',
                onTap: () => _push(context, const LibraryBackupPage()),
              ),
              ClassicMineEntryRow(
                icon: LucideIcons.rss,
                label: 'RSS 订阅',
                onTap: () => _push(context, const RssSubscriptionsPage()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 我的 页底部的入口列表。应用设置在标题栏齿轮。
///
/// 手机把常用工具提到历史记录下方，这里只留「关于」。
class ClassicMineEntries extends StatelessWidget {
  final bool showTools;

  const ClassicMineEntries({super.key, this.showTools = true});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: homeSectionGap),
      child: Column(
        children: [
          Divider(height: 1, thickness: 0.6, color: palette.line),
          if (showTools) ...[
            ClassicMineEntryRow(
              icon: LucideIcons.rss,
              label: 'RSS 订阅',
              onTap: () => _push(context, const RssSubscriptionsPage()),
            ),
            ClassicMineEntryRow(
              icon: LucideIcons.hard_drive_download,
              label: '离线缓存',
              onTap: () => _showCacheChoices(context),
            ),
            ClassicMineEntryRow(
              icon: LucideIcons.archive_restore,
              label: '备份与导入',
              onTap: () => _push(context, const LibraryBackupPage()),
            ),
          ],
          ClassicMineEntryRow(
            icon: LucideIcons.info,
            label: '关于',
            onTap: () => _push(context, const AboutPage()),
          ),
        ],
      ),
    );
  }
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

void _showCacheChoices(BuildContext context) =>
    _push(context, const CachedLibraryPage());

class ClassicMineEntryRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const ClassicMineEntryRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      semanticLabel: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Row(
            children: [
              Icon(icon, size: 18, color: palette.muted),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                    color: palette.ink,
                  ),
                ),
              ),
              Icon(LucideIcons.chevron_right, size: 16, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}
