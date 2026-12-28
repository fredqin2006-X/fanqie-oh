import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../services/boss_key_service.dart';
import '../services/playback_hotkey_preferences.dart';
import '../services/playback_hotkey_service.dart';
import '../services/platform_capabilities.dart';
import '../widgets/settings/desktop_hotkey_recorder.dart';
import '../widgets/settings/settings_archive_rows.dart';
import 'settings_category_page.dart';

class PlaybackHotkeySettingsPage extends StatefulWidget {
  const PlaybackHotkeySettingsPage({super.key});

  @override
  State<PlaybackHotkeySettingsPage> createState() =>
      _PlaybackHotkeySettingsPageState();
}

class _PlaybackHotkeySettingsPageState
    extends State<PlaybackHotkeySettingsPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(PlaybackHotkeyPreferences.instance.load());
  }

  Future<void> _apply(Future<BossKeyApplyResult> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await action();
      if (!result.ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result.errorMessage ?? '快捷键设置失败')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = PlaybackHotkeyPreferences.instance;
    final service = PlaybackHotkeyService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        prefs.enabled,
        prefs.shortcut,
        service.status,
      ]),
      builder: (context, _) => SettingsCategoryPage(
        title: '全局播放快捷键',
        code: 'SYSTEM / PLAYBACK HOTKEY',
        items: [
          SettingsItem(
            icon: CupertinoIcons.playpause,
            title: '启用全局播放/暂停',
            rowBuilder: (_) => SettingsToggleRow(
              key: const ValueKey('settings-playback-hotkey-toggle'),
              icon: CupertinoIcons.playpause,
              title: '启用全局播放/暂停',
              description: supportsSystemTts
                  ? '在其他应用或窗口失焦时，切换最近播放的听书、系统朗读或视频；没有播放会话时不执行操作'
                  : '在其他应用或窗口失焦时，切换最近播放的听书或视频；没有播放会话时不执行操作',
              value: prefs.enabled.value,
              optimistic: false,
              onChanged: _busy
                  ? null
                  : (value) => _apply(() => service.setEnabled(value)),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.keyboard,
            title: '自定义快捷键',
            subtitle: '与老板键及其他应用冲突时会提示，并保留原快捷键',
            trailing: Text(prefs.shortcut.value.formatLabel()),
            onTap: _busy
                ? null
                : (context, _) => showDialog<Object>(
                    context: context,
                    builder: (_) => DesktopHotkeyRecorderDialog(
                      initialShortcut: prefs.shortcut.value,
                      playback: true,
                    ),
                  ),
          ),
          SettingsItem(
            icon: CupertinoIcons.arrow_counterclockwise,
            title: '恢复默认快捷键',
            subtitle: PlaybackHotkeyPreferences.defaultShortcut.formatLabel(),
            onTap: _busy
                ? null
                : (_, _) => _apply(
                    () => service.updateShortcut(
                      PlaybackHotkeyPreferences.defaultShortcut,
                    ),
                  ),
          ),
          SettingsItem(
            icon: CupertinoIcons.info,
            title: '使用说明',
            rowBuilder: (_) => SettingsHint(
              service.status.value.errorMessage ??
                  (service.status.value.registered
                      ? '全局监听已生效；修改快捷键立即生效，再次按下切换播放或暂停。'
                      : '默认关闭。开启后快捷键在应用内外均可使用，关闭或退出应用会释放注册。'),
            ),
          ),
        ],
      ),
    );
  }
}
