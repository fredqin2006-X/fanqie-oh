import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/core_library_manager.dart';
import '../services/desktop_platform.dart' show isIOSPlatform, isWindowsDesktop;
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/settings/settings_presentation.dart';

class CoreLibraryPage extends StatefulWidget {
  const CoreLibraryPage({super.key});

  @override
  State<CoreLibraryPage> createState() => _CoreLibraryPageState();
}

class _CoreLibraryPageState extends State<CoreLibraryPage> {
  final _manager = CoreLibraryManager.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_manager.refreshState());
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await _manager.pickAndImportCore();
      if (result == null || !mounted) return;
      final choice = await showDialog<_CoreActivationChoice>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('核心库已验证'),
          content: const Text('请选择导入核心何时生效。当前运行中的核心不会被替换。'),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, _CoreActivationChoice.nextLaunch),
              child: const Text('下次打开时生效'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, _CoreActivationChoice.restart),
              child: const Text('立即重启生效'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == _CoreActivationChoice.nextLaunch) {
        _showMessage('已保存导入核心，下次打开 App 时生效');
        return;
      }
      final restarted = await _manager.restartNow();
      if (!restarted && mounted) {
        _showMessage('当前平台无法安全自动重启，导入核心将在下次打开时生效');
      }
    } on CoreLibraryImportException catch (error) {
      if (mounted) _showMessage(error.message);
    } catch (_) {
      if (mounted) _showMessage('导入核心库失败，请选择正确的平台文件');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _manager.restoreBundledCore();
      if (mounted) _showMessage('已恢复内置核心，下次打开 App 时生效');
    } catch (_) {
      if (mounted) _showMessage('恢复内置核心失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CoreLibraryState>(
      valueListenable: _manager.state,
      builder: (context, state, _) {
        final page = SettingsScaffold(
          title: '核心库',
          showBack: Navigator.of(context).canPop(),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsGroupCard(
                children: [
                  SettingsRow(
                    icon: CupertinoIcons.square_stack_3d_up,
                    iconTile: true,
                    title: '当前核心',
                    subtitle: state.version == null
                        ? state.activeSourceLabel
                        : '${state.activeSourceLabel} · ${state.version}',
                    trailing: state.pendingRestart ? const Text('待重启') : null,
                  ),
                  if (state.pendingRestart)
                    SettingsRow(
                      icon: LucideIcons.info,
                      iconTile: true,
                      title: '已验证导入核心',
                      subtitle: '选择“立即重启生效”或下次打开时生效后才会启用',
                      showChevron: false,
                    ),
                  if (!isIOSPlatform)
                    SettingsRow(
                      icon: CupertinoIcons.folder_badge_plus,
                      iconTile: true,
                      title: _busy ? '正在校验…' : '导入核心库',
                      subtitle: '按本机平台、架构、接口和加载能力校验',
                      onTap: _busy ? null : _import,
                    ),
                  if (state.source == CoreLibrarySource.imported)
                    SettingsRow(
                      icon: CupertinoIcons.arrow_counterclockwise,
                      iconTile: true,
                      title: '恢复内置核心',
                      subtitle: '停用并删除已导入核心文件',
                      onTap: _busy ? null : _restore,
                    ),
                ],
              ),
              SizedBox(height: isWindowsDesktop ? 14 : 16),
              Text(
                isIOSPlatform
                    ? 'iOS 核心随 App 静态链接，不支持导入或运行时更换。更新核心需安装新版 App。'
                    : '导入核心只保存在 App 私有目录。macOS 若被系统签名策略拒绝，系统会保留内置核心。',
                style: TextStyle(
                  color: HomePalette.of(context).muted,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        );
        return isWindowsDesktop ? page : SettingsPresentation(child: page);
      },
    );
  }
}

enum _CoreActivationChoice { restart, nextLaunch }
