import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_library_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/rss_subscriptions_page.dart';
import '../../pages/settings_page.dart';
import '../../services/app_style_tokens.dart';
import '../wenku/wenku_ui.dart';

import 'package:flutter_lucide/flutter_lucide.dart';

/// “我的”页的入口卡片，顺序沿用 Wenku8 Flutter 的设置／数据分层。
class MineEntries extends StatelessWidget {
  const MineEntries({super.key});

  @override
  Widget build(BuildContext context) {
    final style = AppStyleTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FeatureEntry(
          key: const ValueKey('mine-rss-subscriptions'),
          title: 'RSS 订阅',
          subtitle: '添加 RSS 或 Atom 源并阅读文章',
          icon: LucideIcons.rss,
          onTap: () => _push(context, const RssSubscriptionsPage()),
        ),
        SizedBox(height: style.entryGap),
        FeatureEntry(
          key: const ValueKey('mine-settings'),
          title: '设置',
          subtitle: '阅读、外观、播放与本地数据',
          icon: CupertinoIcons.settings,
          onTap: () => _push(context, const SettingsPage()),
        ),
        SizedBox(height: style.entryGap),
        FeatureEntry(
          key: const ValueKey('mine-cache'),
          title: '离线缓存',
          subtitle: '查看下载进度与管理离线内容',
          icon: CupertinoIcons.tray_arrow_down,
          onTap: () => _showCacheChoices(context),
        ),
        SizedBox(height: style.entryGap),
        FeatureEntry(
          key: const ValueKey('mine-backup'),
          title: '备份与导入',
          subtitle: '本机备份、恢复与外部书架导入',
          icon: CupertinoIcons.archivebox,
          onTap: () => _push(context, const LibraryBackupPage()),
        ),
        SizedBox(height: style.entryGap),
        // 上游“关于”副标题显示版本与更新状态；fqapp 没有 AppUpdates 模块，
        // 这里用静态说明替代。
        FeatureEntry(
          key: const ValueKey('mine-about'),
          title: '关于',
          subtitle: '版本与应用信息',
          icon: CupertinoIcons.info_circle,
          onTap: () => _push(context, const AboutPage()),
        ),
      ],
    );
  }
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

void _showCacheChoices(BuildContext context) =>
    _push(context, const CachedLibraryPage());
