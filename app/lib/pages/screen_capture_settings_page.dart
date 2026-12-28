import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../services/screen_capture_protection.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';

class ScreenCaptureSettingsPage extends StatefulWidget {
  const ScreenCaptureSettingsPage({super.key});

  @override
  State<ScreenCaptureSettingsPage> createState() =>
      _ScreenCaptureSettingsPageState();
}

class _ScreenCaptureSettingsPageState extends State<ScreenCaptureSettingsPage> {
  bool _loading = true;
  bool _busy = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    final loaded = await ScreenCaptureProtection.instance.load();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadFailed = !loaded;
    });
  }

  Future<void> _setEnabled(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    final applied = await ScreenCaptureProtection.instance.setEnabled(value);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!applied) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('截图保护设置失败，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final supported = ScreenCaptureProtection.supported;
    final description = supported
        ? '使用 Android FLAG_SECURE，阻止系统截图和系统录屏捕获此应用窗口。默认为关闭。'
        : '当前平台不支持系统级截图或录屏拦截，此开关不可用。';

    return SettingsArchivePage(
      title: '截图与录屏保护',
      code: 'SECURITY / SCREEN CAPTURE',
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(
          children: [
            if (_loading && supported)
              const SettingsMessage(message: '正在读取 Android 截图保护状态…')
            else if (_loadFailed)
              SettingsMessage(message: '无法读取 Android 截图保护状态。', error: true)
            else
              SettingsGroupCard(
                children: [
                  ListenableBuilder(
                    listenable: ScreenCaptureProtection.instance.enabled,
                    builder: (context, _) => SettingsToggleRow(
                      key: const ValueKey('screen-capture-protection-toggle'),
                      icon: CupertinoIcons.eye_slash,
                      title: '阻止系统截图与录屏',
                      description: description,
                      value:
                          supported &&
                          ScreenCaptureProtection.instance.enabled.value,
                      optimistic: false,
                      onChanged: supported && !_busy ? _setEnabled : null,
                    ),
                  ),
                ],
              ),
            if (_loadFailed) ...[
              const SizedBox(height: 12),
              SettingsAction(
                icon: LucideIcons.rotate_cw,
                label: '重新读取',
                onPressed: _load,
                style: SettingsActionStyle.outlined,
              ),
            ],
            if (!supported) ...[
              const SizedBox(height: 12),
              const SettingsHint(
                '此平台不会遮挡最近任务预览，也不会阻止系统或第三方工具截图、录屏。',
                emphasis: true,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
