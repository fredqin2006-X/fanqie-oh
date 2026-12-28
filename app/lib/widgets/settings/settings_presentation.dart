import 'package:flutter/widgets.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import 'classic_settings_icons.dart';

/// Opts the mobile settings index and its immediate categories into the flat
/// presentation. Shared rows elsewhere and the Windows panes keep their style.
class SettingsPresentation extends InheritedWidget {
  const SettingsPresentation({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsPresentation>() !=
      null;

  @override
  bool updateShouldNotify(SettingsPresentation oldWidget) => false;
}

IconData settingsPresentationIcon(String title, IconData fallback) =>
    switch (title) {
      'appearance' || '外观设置' || '外观与显示' || '主题风格' => LucideIcons.palette,
      'reading' || '阅读设置' => LucideIcons.book_open,
      'media' || '听书设置' || '听书与短剧' => LucideIcons.headphones,
      '短剧设置' => LucideIcons.film,
      'general' || '功能设置' || '通用与安全' => LucideIcons.sliders_horizontal,
      'data' || '数据管理' || '数据与同步' => LucideIcons.folder,
      '同步设置' || '多端同步' => LucideIcons.refresh_cw,
      'extensions' || '书源与扩展' => LucideIcons.blocks,
      '书源插件' => LucideIcons.package,
      'Legado 书源' => LucideIcons.file_search,
      '核心库' || '当前核心' => LucideIcons.layers,
      'network' || '网络设置' || '网络与服务' || '接口服务' => LucideIcons.wifi,
      '线路与接口' => LucideIcons.server,
      '局域网传书' => LucideIcons.router,
      'about' || '关于' => LucideIcons.info,
      '导入核心库' || '正在校验…' => LucideIcons.folder_plus,
      '恢复内置核心' => LucideIcons.rotate_ccw,
      '主题切换动画' => LucideIcons.droplet,
      '平板模式' => LucideIcons.tablet,
      '书架顶部样式' => LucideIcons.panels_top_left,
      '默认音色' => LucideIcons.headphones,
      '默认倍速' => LucideIcons.gauge,
      '振动反馈' => LucideIcons.vibrate,
      '代理设置' => LucideIcons.arrow_right_left,
      '全局播放快捷键' => LucideIcons.play,
      '启动默认页' => LucideIcons.house,
      '启动时自动打开上次阅读' => LucideIcons.book_open_check,
      '本地 TXT 目录规则' => LucideIcons.list_tree,
      '应用锁' => LucideIcons.lock,
      '截图与录屏保护' => LucideIcons.shield_ban,
      '离线缓存' => LucideIcons.hard_drive_download,
      '短剧功能' => LucideIcons.clapperboard,
      'AI 阅读优化' => LucideIcons.sparkles,
      'Legado HTTP 朗读' => LucideIcons.globe,
      '语言设置' => LucideIcons.globe,
      _ => classicSettingsIcon(title, fallback),
    };
