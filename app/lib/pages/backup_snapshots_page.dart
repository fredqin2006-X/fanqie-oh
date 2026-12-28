import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/backup_snapshot_store.dart';
import '../services/sync/multi_device_sync_service.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Displays automatic pre-restore / pre-sync local snapshots and provides
/// one-tap rollback with SHA-256 verification and manual snapshot creation.
class BackupSnapshotsPage extends StatefulWidget {
  const BackupSnapshotsPage({super.key, this.store});

  final BackupSnapshotStore? store;

  @override
  State<BackupSnapshotsPage> createState() => _BackupSnapshotsPageState();
}

class _BackupSnapshotsPageState extends State<BackupSnapshotsPage> {
  late final BackupSnapshotStore _store =
      widget.store ?? BackupSnapshotStore.instance;
  List<BackupSnapshotMeta> _snapshots = const [];
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  String? _message;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final list = await _store.list();
      if (!mounted) return;
      setState(() {
        _snapshots = list;
        _loadError = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _snapshots = const [];
        _loadError = e is FormatException ? e.message : '无法读取快照目录：$e';
        _loading = false;
      });
    }
  }

  Future<void> _createManualSnapshot() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = false;
    });
    try {
      final meta = await _store.capture(reason: '手动创建的恢复点快照');
      if (!mounted) return;
      setState(() {
        _message = '已创建本地快照（${meta.summary}）';
      });
      await _reload();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = true;
        _message = '创建快照失败：$e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rollback(BackupSnapshotMeta meta) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认回滚到此快照？'),
        content: Text(
          '将把本机书架、阅读进度、统计、分组、书签划线、替换规则、主题与便携设置恢复到 ${_formatTime(meta.createdAt)} 的状态（${meta.summary}）。\n\n'
          '不会修改任何账号凭据、API Key 或 WebDAV 密码。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('snapshot-rollback-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认回滚'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = false;
    });
    try {
      if (identical(_store, BackupSnapshotStore.instance)) {
        await MultiDeviceSyncService.instance.rollbackToSnapshot(meta.id);
      } else {
        await _store.rollback(meta.id);
      }
      if (!mounted) return;
      setState(() {
        _message = '已回滚至 ${_formatTime(meta.createdAt)} 的快照，本机数据与设置已生效。';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = true;
        _message = e is FormatException ? e.message : '回滚失败：$e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(BackupSnapshotMeta meta) async {
    if (_busy) return;
    try {
      await _store.delete(meta.id);
      await _reload();
    } catch (_) {}
  }

  static String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SettingsArchivePage(
      title: '快照与回滚',
      code: 'BACKUP / ROLLBACK SNAPSHOTS',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    SettingsHint(
                      '每次恢复本地备份或合并云端同步前，系统会自动生成一份带 SHA-256 校验的本地压缩快照（最多保留最近 10 份，不含任何密码或凭据），发现误恢复可一键回滚。',
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: const Key('snapshot-create-now'),
                      onPressed: _busy ? null : _createManualSnapshot,
                      icon: const Icon(LucideIcons.camera, size: 17),
                      label: Text(_busy ? '处理中…' : '立即创建恢复点快照'),
                    ),
                    if (_message case final message?) ...[
                      const SizedBox(height: 14),
                      SettingsMessage(message: message, error: _error),
                    ],
                    const SizedBox(height: 18),
                    if (_loadError case final loadError?)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Column(
                          children: [
                            SettingsMessage(message: loadError, error: true),
                            const SizedBox(height: 12),
                            OutlinedButton(
                              key: const Key('snapshot-reload-retry'),
                              onPressed: _busy ? null : _reload,
                              child: const Text('重试加载快照'),
                            ),
                          ],
                        ),
                      )
                    else if (_snapshots.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            '暂无历史快照。恢复备份、云端同步或点击上方按钮后将自动在此记录。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      )
                    else
                      for (final meta in _snapshots)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Card(
                            key: ValueKey('snapshot-card-${meta.id}'),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        LucideIcons.clock,
                                        size: 16,
                                        color: palette.muted,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          meta.reason,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w600,
                                            color: palette.ink,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        _formatBytes(meta.byteLength),
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: palette.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _formatTime(meta.createdAt),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: palette.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    meta.summary,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: palette.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      TextButton.icon(
                                        key: Key('snapshot-delete-${meta.id}'),
                                        onPressed: _busy
                                            ? null
                                            : () => _delete(meta),
                                        icon: const Icon(
                                          LucideIcons.trash,
                                          size: 15,
                                        ),
                                        label: const Text('删除'),
                                      ),
                                      const SizedBox(width: 8),
                                      FilledButton.tonalIcon(
                                        key: Key(
                                          'snapshot-rollback-${meta.id}',
                                        ),
                                        onPressed: _busy
                                            ? null
                                            : () => _rollback(meta),
                                        icon: const Icon(
                                          LucideIcons.rotate_ccw,
                                          size: 15,
                                        ),
                                        label: const Text('回滚此快照'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            ),
    );
  }
}
