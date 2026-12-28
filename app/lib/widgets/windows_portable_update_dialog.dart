import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/material.dart';

import '../services/app_build_info.dart';
import '../services/windows_portable_update.dart';
import '../services/windows_update_check.dart';

enum _Phase {
  checking,
  manual,
  available,
  downloading,
  verifying,
  restarting,
  failed,
}

/// All Windows builds share the existing channel and release-page checks.
/// Portable installs get an extra confirmation only after launcher verification.
class WindowsUpdateDialog extends StatefulWidget {
  const WindowsUpdateDialog({super.key, required this.check, this.portable});

  final WindowsUpdateCheck check;
  final WindowsPortableUpdate? portable;

  @override
  State<WindowsUpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<WindowsUpdateDialog> {
  late final recovery = widget.portable?.recovered == true
      ? widget.portable!.recovery
      : null;
  _Phase phase = _Phase.checking;
  WindowsUpdateResult? result;
  double progress = 0;
  int bytes = 0;
  UpdateFailure? failure;
  String failureStage = '';
  String? copyStatus;
  bool cancelling = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  void _failed(Object reason) {
    if (!mounted) return;
    final error = reason is UpdateFailure ? reason : const UpdateFailure('IO');
    setState(() {
      final checkingSpace =
          error.code == 'SPACE_CHECK' || error.requiredBytes != null;
      failureStage = switch (phase) {
        _Phase.verifying when checkingSpace => '解压前空间检查',
        _ when checkingSpace => '下载前空间检查',
        _Phase.checking when result != null => '检查更新清单',
        _Phase.downloading => '下载更新包',
        _Phase.verifying => '校验和解压',
        _Phase.restarting => '保存并重启',
        _ => '检查发布信息',
      };
      phase = error.manual ? _Phase.manual : _Phase.failed;
      failure = error;
    });
  }

  Future<void> _check() async {
    try {
      final portable = widget.portable;
      if (portable == null) {
        final manual = await widget.check.check();
        if (!mounted) return;
        setState(() {
          result = manual;
          phase = _Phase.manual;
        });
        return;
      }
      final plan = await widget.check.checkPortable();
      if (!mounted) return;
      final candidate = plan.candidate;
      if (plan.result.status != UpdateStatus.available || candidate == null) {
        setState(() {
          result = plan.result;
          phase = _Phase.manual;
        });
        return;
      }
      setState(() => result = plan.result);
      await portable.check(candidate);
      if (!mounted) return;
      setState(() {
        bytes = candidate.bytes;
        phase = _Phase.available;
      });
    } catch (e) {
      _failed(e);
    }
  }

  bool get _canRetry =>
      phase == _Phase.failed ||
      (phase == _Phase.manual &&
          widget.portable != null &&
          (result?.status == UpdateStatus.unavailable ||
              result?.status == UpdateStatus.rateLimited));

  void _retry() {
    if (!_canRetry) return;
    setState(() {
      result = null;
      phase = _Phase.checking;
      cancelling = false;
      failure = null;
      copyStatus = null;
    });
    _check();
  }

  Future<void> _install() async {
    if (phase != _Phase.available) return;
    final portable = widget.portable!;
    setState(() {
      phase = _Phase.downloading;
      progress = 0;
      copyStatus = null;
    });
    try {
      await portable.stage((value) {
        if (!mounted) return;
        setState(() {
          if (value == null) {
            phase = _Phase.verifying;
          } else {
            progress = value;
          }
        });
      });
      if (!mounted) return;
      if (cancelling) throw const UpdateFailure('CANCELLED');
      setState(() => phase = _Phase.restarting);
      await portable.restart();
    } catch (e) {
      _failed(e);
    }
  }

  static final _version = RegExp(r'^\d{1,9}(?:\.\d{1,9}){2}(?: \(\d{1,9}\))?$');
  static final _target = RegExp(
    r'^\d{1,9}(?:\.\d{1,9}){2}(?: · [0-9a-f]{7})?$',
  );

  // Build a report from fixed labels and validated build identifiers only.
  // Never copy exception text, URLs, the release response or launcher logs.
  String? _diagnostics(String message, String detail) {
    if (widget.portable == null || failure?.code == 'CANCELLED') return null;
    final code =
        failure?.code ??
        switch (result?.status) {
          UpdateStatus.available when phase == _Phase.manual => 'NO_METADATA',
          UpdateStatus.unverified => 'UNVERIFIED',
          UpdateStatus.unsupported => 'UNSUPPORTED',
          UpdateStatus.rateLimited => 'RATE_LIMITED',
          UpdateStatus.unavailable => 'UNAVAILABLE',
          _ => null,
        };
    if (code == null && recovery == null) return null;

    final update = widget.check;
    final current = AppBuildInfo.formatLabel(
      channel: update.channel,
      revision: update.revision,
      version: _version.hasMatch(update.version) ? update.version : '未知版本',
    );
    final target = result?.target;
    return [
      '什锦铺 Windows 便携版更新诊断',
      '当前版本：$current',
      if (target != null && _target.hasMatch(target)) '发布版本：$target',
      if (code != null) ...[
        '阶段：${failure == null ? "检查发布信息" : failureStage}',
        '错误码：$code',
        '原因：${detail.isEmpty ? message : detail}',
      ] else
        '阶段：启动恢复',
      if (failure?.requiredBytes case final needed?) ...[
        '所需空间：$needed B',
        '可用空间：${failure!.availableBytes} B',
      ],
      if (recovery case final previous?)
        '上次回滚：${previous.code} · ${previous.message}',
    ].join('\n');
  }

  Future<void> _copy(String report) async {
    final originalPhase = phase;
    var status = '已复制诊断';
    try {
      await Clipboard.setData(ClipboardData(text: report));
    } on Object {
      status = '复制失败，请重试';
    }
    if (mounted && originalPhase == phase) setState(() => copyStatus = status);
  }

  @override
  void dispose() {
    if (phase == _Phase.downloading ||
        phase == _Phase.checking ||
        phase == _Phase.verifying) {
      widget.portable?.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final update = widget.check;
    final channel = AppBuildInfo.channelLabelFor(update.channel);
    final checking = phase == _Phase.checking;
    final transferring =
        phase == _Phase.downloading || phase == _Phase.verifying;
    final busy = transferring || phase == _Phase.restarting;
    final message = switch (result?.status) {
      UpdateStatus.available => '发现新的 Windows $channel',
      UpdateStatus.current => '已是当前 Windows $channel',
      UpdateStatus.behind => '官方$channel比当前版本早，建议保留当前版本。',
      UpdateStatus.unverified => '无法确认 Windows 构建的更新顺序，请查看发布说明。',
      UpdateStatus.unsupported => '无法确认此构建的官方更新频道，可手动查看发布页。',
      UpdateStatus.rateLimited => 'GitHub 请求受限，请稍后重试。',
      UpdateStatus.unavailable => '暂时无法获取发布信息，请检查网络后重试。',
      null => checking ? '正在检查 Windows $channel…' : '暂时无法获取发布信息。',
    };
    final detail = switch (phase) {
      _Phase.checking => result != null ? '正在验证更新清单…' : '',
      _Phase.available =>
        '将下载 ${(bytes / 1048576).toStringAsFixed(1)} MB 的官方便携包。校验通过后，将保存阅读进度、退出并重启。',
      _Phase.downloading =>
        cancelling ? '正在取消…' : '正在下载  ${(progress * 100).floor()}%',
      _Phase.verifying => cancelling ? '正在取消…' : '正在验证签名、解压并检查程序文件…',
      _Phase.restarting => '正在保存数据并重启…',
      _Phase.failed => failure!.message,
      _Phase.manual when failure != null => failure!.message,
      _Phase.manual
          when widget.portable != null &&
              result?.status == UpdateStatus.available =>
        '本次发布缺少可验证的便携版更新信息，请查看发布页。',
      _Phase.manual => '',
    };
    final report = busy || checking ? null : _diagnostics(message, detail);
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: const Text('检查更新'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (recovery case final previous?) ...[
              Text(previous.message),
              const SizedBox(height: 12),
            ],
            Text(message),
            if (result?.target case final target?) ...[
              const SizedBox(height: 12),
              Text(
                '当前  ${AppBuildInfo.formatLabel(channel: update.channel, revision: update.revision, version: update.version)}',
              ),
              Text('发布  $target'),
            ],
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(detail),
            ],
            if (report != null) ...[
              const SizedBox(height: 8),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => _copy(report),
                    icon: const Icon(Icons.copy_outlined, size: 16),
                    label: const Text('复制诊断'),
                  ),
                  if (copyStatus case final status?) Text(status),
                ],
              ),
            ],
            if (busy || checking) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: phase == _Phase.downloading ? progress : null,
              ),
            ],
          ],
        ),
        actions: [
          if (!busy)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          if (!busy && !checking)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('查看发布页'),
            ),
          if (_canRetry) TextButton(onPressed: _retry, child: const Text('重试')),
          if (transferring)
            TextButton(
              onPressed: cancelling
                  ? null
                  : () {
                      setState(() => cancelling = true);
                      widget.portable!.cancel();
                    },
              child: const Text('取消更新'),
            ),
          if (phase == _Phase.available)
            FilledButton(onPressed: _install, child: const Text('更新并重启')),
        ],
      ),
    );
  }
}
