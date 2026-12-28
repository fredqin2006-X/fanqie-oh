import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../services/app_lock_service.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

class AppLockSettingsPage extends StatefulWidget {
  const AppLockSettingsPage({this.service, super.key});

  final AppLockService? service;

  @override
  State<AppLockSettingsPage> createState() => _AppLockSettingsPageState();
}

class _AppLockSettingsPageState extends State<AppLockSettingsPage> {
  late final AppLockService _service =
      widget.service ?? AppLockService.instance;
  final _setupPasscode = TextEditingController();
  final _setupConfirmation = TextEditingController();
  final _disablePasscode = TextEditingController();

  @override
  void initState() {
    super.initState();
    _service.addListener(_refresh);
    _service.load();
  }

  @override
  void dispose() {
    _service.removeListener(_refresh);
    _setupPasscode.dispose();
    _setupConfirmation.dispose();
    _disablePasscode.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _enable() async {
    final passcode = _setupPasscode;
    final confirmation = _setupConfirmation;
    try {
      final enabled = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          var saving = false;
          String? error;
          return StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              title: const Text('设置应用锁'),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('设置 6 位数字密码，并再次输入确认。密码只保存在系统安全存储中。'),
                  const SizedBox(height: 16),
                  _passcodeField(
                    key: const ValueKey('app-lock-setup-pin'),
                    controller: passcode,
                    label: '输入 6 位数字密码',
                  ),
                  const SizedBox(height: 12),
                  _passcodeField(
                    key: const ValueKey('app-lock-setup-confirmation'),
                    controller: confirmation,
                    label: '再次输入确认',
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('app-lock-enable-confirm'),
                  onPressed: saving
                      ? null
                      : () async {
                          setDialogState(() {
                            saving = true;
                            error = null;
                          });
                          final result = await _service.enable(
                            passcode: passcode.text,
                            confirmation: confirmation.text,
                          );
                          if (!dialogContext.mounted) return;
                          if (result == AppLockOperationResult.success) {
                            passcode.clear();
                            confirmation.clear();
                            Navigator.of(dialogContext).pop(true);
                          } else {
                            setDialogState(() {
                              saving = false;
                              error = _enableError(result);
                              if (result ==
                                  AppLockOperationResult.confirmationMismatch) {
                                confirmation.clear();
                              }
                            });
                          }
                        },
                  child: saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('保存并启用'),
                ),
              ],
            ),
          );
        },
      );
      if (enabled == true && mounted) setState(() {});
    } finally {
      passcode.clear();
      confirmation.clear();
    }
  }

  Future<void> _disable() async {
    final passcode = _disablePasscode;
    try {
      final disabled = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          var verifying = false;
          String? error;
          return StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              title: const Text('停用应用锁'),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('请先验证当前密码。取消不会更改应用锁。'),
                  const SizedBox(height: 16),
                  _passcodeField(
                    key: const ValueKey('app-lock-disable-pin'),
                    controller: passcode,
                    label: '输入当前密码',
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: verifying
                      ? null
                      : () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('app-lock-disable-confirm'),
                  onPressed: verifying
                      ? null
                      : () async {
                          setDialogState(() {
                            verifying = true;
                            error = null;
                          });
                          final result = await _service.disable(passcode.text);
                          passcode.clear();
                          if (!dialogContext.mounted) return;
                          if (result == AppLockOperationResult.success) {
                            Navigator.of(dialogContext).pop(true);
                          } else {
                            setDialogState(() {
                              verifying = false;
                              error =
                                  result ==
                                      AppLockOperationResult.invalidPasscode
                                  ? '密码错误，请重试'
                                  : '安全存储操作失败，应用锁状态未确认，请重试';
                            });
                          }
                        },
                  child: verifying
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('验证并停用'),
                ),
              ],
            ),
          );
        },
      );
      if (disabled == true && mounted) setState(() {});
    } finally {
      passcode.clear();
    }
  }

  String _enableError(AppLockOperationResult result) => switch (result) {
    AppLockOperationResult.invalidPasscode => '请输入 6 位数字密码',
    AppLockOperationResult.confirmationMismatch => '两次输入不一致，请再次确认',
    AppLockOperationResult.unavailable => '安全存储操作失败，未能确认应用锁状态，请重试',
    AppLockOperationResult.success => '',
  };

  Widget _passcodeField({
    required Key key,
    required TextEditingController controller,
    required String label,
  }) => TextField(
    key: key,
    controller: controller,
    obscureText: true,
    keyboardType: TextInputType.number,
    maxLength: 6,
    textInputAction: TextInputAction.next,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    enableSuggestions: false,
    autocorrect: false,
    decoration: InputDecoration(labelText: label, counterText: ''),
  );

  @override
  Widget build(BuildContext context) => SettingsArchivePage(
    title: '应用锁',
    code: 'SYSTEM / APP LOCK',
    child: ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final status = _service.status;
        final enabled = status == AppLockStatus.enabled;
        final subtitle = switch (status) {
          AppLockStatus.loading => '正在检查系统安全存储…',
          AppLockStatus.disabled => '未启用',
          AppLockStatus.enabled => '已启用；应用返回前需要验证密码',
          AppLockStatus.unavailable => '系统安全存储不可用，锁定状态未确认',
        };
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: featurePadding(context),
              children: [
                SettingsGroupCard(
                  children: [
                    SettingsRow(
                      icon: CupertinoIcons.lock_shield,
                      iconTile: true,
                      title: '应用锁状态',
                      subtitle: subtitle,
                    ),
                    if (status == AppLockStatus.disabled)
                      SettingsRow(
                        key: const ValueKey('app-lock-enable-action'),
                        icon: CupertinoIcons.lock,
                        iconTile: true,
                        title: '启用应用锁',
                        subtitle: '设置并确认 6 位数字密码',
                        onTap: _enable,
                      )
                    else if (enabled)
                      SettingsRow(
                        key: const ValueKey('app-lock-disable-action'),
                        icon: CupertinoIcons.lock_open,
                        iconTile: true,
                        title: '停用应用锁',
                        subtitle: '需要验证当前密码',
                        onTap: _disable,
                      )
                    else
                      SettingsRow(
                        icon: CupertinoIcons.refresh,
                        iconTile: true,
                        title: '重试安全存储',
                        onTap: () => _service.load(retry: true),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '应用锁在冷启动和应用完全进入后台后生效。短暂的系统通知或窗口失焦不会触发锁定；取消设置不会保存密码。',
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
