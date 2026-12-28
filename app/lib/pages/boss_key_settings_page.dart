import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../services/boss_key_preferences.dart';
import '../services/boss_key_service.dart';
import '../services/platform_capabilities.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/settings/desktop_hotkey_recorder.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Desktop settings page for configuring the global boss key.
class BossKeySettingsPage extends StatefulWidget {
  const BossKeySettingsPage({super.key});

  @override
  State<BossKeySettingsPage> createState() => _BossKeySettingsPageState();
}

class _BossKeySettingsPageState extends State<BossKeySettingsPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(BossKeyPreferences.instance.load());
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await BossKeyService.instance.setEnabled(enabled);
      if (!mounted) return;
      if (!result.ok && result.errorMessage != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result.errorMessage!)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openRecorder() async {
    if (_busy) return;
    final current = BossKeyPreferences.instance.shortcut.value;
    final updated = await showDialog<BossKeyShortcut>(
      context: context,
      barrierDismissible: true,
      builder: (_) => DesktopHotkeyRecorderDialog(initialShortcut: current),
    );
    if (!mounted || updated == null) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('老板键已更新为 ${updated.formatLabel()}')));
  }

  Future<void> _resetDefault() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await BossKeyService.instance.updateShortcut(
        BossKeyShortcut.defaultShortcut,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.ok
                ? '已恢复默认快捷键 ${BossKeyShortcut.defaultShortcut.formatLabel()}'
                : (result.errorMessage ?? '恢复默认快捷键失败'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final prefs = BossKeyPreferences.instance;
    final service = BossKeyService.instance;
    // The classic shell extends behind its AppBar. Read the clearance before
    // that shell adds its own MediaQuery padding.
    final classicTopPadding = featurePadding(context).top;

    return SettingsArchivePage(
      title: '老板键',
      code: 'SYSTEM / BOSS KEY',
      child: ListenableBuilder(
        listenable: Listenable.merge([
          prefs.enabled,
          prefs.shortcut,
          prefs.pauseWhenHidden,
          service.status,
        ]),
        builder: (context, _) {
          final enabled = prefs.enabled.value;
          final shortcut = prefs.shortcut.value;
          final status = service.status.value;
          final isDefault = shortcut == BossKeyShortcut.defaultShortcut;
          final shortcutLabel = shortcut.formatLabel();

          final rows = <Widget>[
            SettingsToggleRow(
              key: const ValueKey('settings-boss-key-toggle'),
              icon: CupertinoIcons.eye_slash,
              title: '启用老板键',
              description: '按下全局快捷键隐藏窗口（含任务栏），再按一次恢复；播放行为由下方设置决定',
              value: enabled,
              optimistic: false,
              onChanged: _busy ? null : _setEnabled,
            ),
            GlassSettingMenu<bool>(
              icon: CupertinoIcons.playpause,
              label: '隐藏时',
              value: prefs.pauseWhenHidden.value,
              options: const {true: '暂停播放', false: '继续后台播放'},
              reduceMotion: MediaQuery.disableAnimationsOf(context),
              onChanged: (pause) async {
                if (!await prefs.setPauseWhenHidden(pause) && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('隐藏播放行为保存失败，请重试')),
                  );
                }
              },
            ),
            if (classic)
              SettingsRow(
                key: const ValueKey('settings-boss-key-shortcut'),
                icon: LucideIcons.keyboard,
                iconTile: true,
                title: '自定义快捷键',
                subtitle: '点击后按下想绑定的组合键（支持隐藏或失焦后全局触发）',
                value: shortcutLabel,
                onTap: _busy ? null : _openRecorder,
              )
            else
              SettingsLinkRow(
                key: const ValueKey('settings-boss-key-shortcut'),
                icon: CupertinoIcons.keyboard,
                title: '自定义快捷键',
                subtitle: '点击后按下想绑定的组合键（支持隐藏或失焦后全局触发）',
                trailing: _ShortcutBadge(label: shortcutLabel),
                onTap: _busy ? null : _openRecorder,
              ),
            if (!isDefault)
              if (classic)
                SettingsRow(
                  key: const ValueKey('settings-boss-key-reset'),
                  icon: LucideIcons.rotate_ccw,
                  iconTile: true,
                  title: '恢复默认快捷键',
                  subtitle:
                      '重置为 ${BossKeyShortcut.defaultShortcut.formatLabel()}',
                  showChevron: false,
                  onTap: _busy ? null : _resetDefault,
                )
              else
                SettingsLinkRow(
                  key: const ValueKey('settings-boss-key-reset'),
                  icon: CupertinoIcons.arrow_counterclockwise,
                  title: '恢复默认快捷键',
                  subtitle:
                      '重置为 ${BossKeyShortcut.defaultShortcut.formatLabel()}',
                  onTap: _busy ? null : _resetDefault,
                ),
          ];

          final notice = _buildStatusNotice(
            context,
            classic: classic,
            enabled: enabled,
            shortcutLabel: shortcutLabel,
            status: status,
          );

          if (classic) {
            return ListView(
              key: const PageStorageKey('settings-boss-key-classic'),
              padding: EdgeInsets.fromLTRB(16, classicTopPadding, 16, 12),
              children: [
                SettingsGroupCard(children: rows),
                const SizedBox(height: 12),
                notice,
              ],
            );
          }

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                key: const PageStorageKey('settings-boss-key'),
                padding: featurePadding(context).add(
                  EdgeInsets.only(
                    left: MediaQuery.paddingOf(context).left,
                    right: MediaQuery.paddingOf(context).right,
                  ),
                ),
                children: [
                  SettingsPanel(children: rows),
                  const SizedBox(height: 14),
                  notice,
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusNotice(
    BuildContext context, {
    required bool classic,
    required bool enabled,
    required String shortcutLabel,
    required BossKeyStatus status,
  }) {
    final palette = HomePalette.of(context);
    final hasError = status.errorMessage != null;
    final String headline;
    final String body;
    final IconData icon;
    final Color iconColor;

    if (!status.globalHotkeySupported) {
      headline = '当前会话不支持全局老板键';
      body = status.errorMessage ?? '当前桌面会话无法监听隐藏后的全局快捷键，已禁用隐藏以防窗口无法恢复。';
      icon = LucideIcons.triangle_alert;
      iconColor = palette.accentText;
    } else if (hasError) {
      headline = '全局快捷键未生效';
      body = status.errorMessage!;
      icon = LucideIcons.triangle_alert;
      iconColor = palette.accentText;
    } else if (enabled && status.registered) {
      headline = '全局监听已生效（$shortcutLabel）';
      body = BossKeyPreferences.instance.pauseWhenHidden.value
          ? '隐藏时暂停${supportsSystemTts ? '短剧、听书和系统朗读' : '短剧和听书'}；再次按下 $shortcutLabel 恢复窗口并聚焦，播放不会自动恢复。'
          : '隐藏时继续后台播放；再次按下 $shortcutLabel 恢复窗口并聚焦。';
      icon = LucideIcons.shield_check;
      iconColor = palette.accentText;
    } else {
      headline = '使用说明';
      body = '开启后，随时按下 $shortcutLabel 即可隐藏窗口和任务栏入口；按「隐藏时」设置暂停或继续播放，再按一次恢复窗口。';
      icon = LucideIcons.info;
      iconColor = palette.muted;
    }

    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 18, color: iconColor),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headline,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: palette.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (classic) {
      return SurfacePanel(padding: const EdgeInsets.all(14), child: content);
    }
    return ContentPanel(padding: const EdgeInsets.all(16), child: content);
  }
}

class _ShortcutBadge extends StatelessWidget {
  const _ShortcutBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.line),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: palette.ink,
        ),
      ),
    );
  }
}
