import 'dart:async';
import 'dart:convert';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../widgets/app_popup_menu.dart';
import '../models/legado_book_source.dart';
import '../services/legado_book_service.dart';
import '../services/legado_source_io.dart';
import '../services/legado_source_store.dart';
import '../services/platform_channel.dart';

/// Optional custom validator callback so Stage 2's full rule/JS engine can plug
/// directly into batch validation while Stage 1 provides real HTTP reachability
/// & rule-structure verification out of the box.
typedef LegadoSourceValidator =
    Future<LegadoSourceCheckResult> Function(LegadoBookSource source);

/// Book Source Manager for Legado JSON book sources:
/// - Import via File / Clipboard / URL / QR Code Image
/// - Export via File / Clipboard / QR Code
/// - Filter by search query & group chips
/// - Enable / disable, edit group, clear per-source isolated session/cookies
/// - Batch validate invalid sources with progress & one-tap disable/delete
class LegadoSourceManagerPage extends StatefulWidget {
  const LegadoSourceManagerPage({super.key, this.validator});

  final LegadoSourceValidator? validator;

  @override
  State<LegadoSourceManagerPage> createState() =>
      _LegadoSourceManagerPageState();
}

class _LegadoSourceManagerPageState extends State<LegadoSourceManagerPage> {
  final _store = LegadoSourceStore.instance;
  final _searchCtrl = TextEditingController();

  String _selectedGroup = '全部';
  bool _checking = false;
  int _checkedCount = 0;
  int _checkTotal = 0;
  int _failedCount = 0;
  String? _statusBanner;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    unawaited(_store.init());
  }

  @override
  void dispose() {
    _store.removeListener(_onChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  List<LegadoBookSource> get _filteredSources {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _store.sources
        .where((s) {
          if (_selectedGroup == '已启用' && !s.enabled) return false;
          if (_selectedGroup == '已禁用' && s.enabled) return false;
          if (_selectedGroup != '全部' &&
              _selectedGroup != '已启用' &&
              _selectedGroup != '已禁用' &&
              !s.groups.contains(_selectedGroup)) {
            return false;
          }
          if (q.isEmpty) return true;
          return s.bookSourceName.toLowerCase().contains(q) ||
              s.bookSourceUrl.toLowerCase().contains(q) ||
              s.bookSourceGroup.toLowerCase().contains(q);
        })
        .toList(growable: false);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _importList(
    List<LegadoBookSource> sources,
    String channel,
  ) async {
    final res = await _store.upsertAll(sources);
    if (!mounted) return;
    setState(() {
      _statusBanner =
          '通过$channel导入完成：新增 ${res.added} 个，更新 ${res.updated} 个（共 ${sources.length} 个书源）';
    });
  }

  Future<void> _importFromFile() async {
    try {
      const group = XTypeGroup(
        label: 'Legado 书源 JSON',
        extensions: ['json', 'txt'],
        uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
      );
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file == null || !mounted) return;
      final list = await LegadoSourceIo.importFromFile(file.path);
      await _importList(list, '本地文件');
    } catch (e) {
      _snack('文件导入失败：$e');
    }
  }

  Future<void> _importFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.trim().isEmpty) {
        _snack('剪贴板为空');
        return;
      }
      final list = await LegadoSourceIo.importFromTextOrUrl(text);
      await _importList(list, '剪贴板');
    } catch (e) {
      _snack('剪贴板导入失败：$e');
    }
  }

  Future<void> _importFromUrlDialog() async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('网络 URL 导入 Legado 书源'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'https://raw.githubusercontent.com/.../shuyuan',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (url == null || url.isEmpty || !mounted) return;
    try {
      setState(() => _statusBanner = '正在从网络拉取书源...');
      final list = await LegadoSourceIo.importFromUrl(url);
      await _importList(list, '网络 URL');
    } catch (e) {
      if (mounted) setState(() => _statusBanner = null);
      _snack('URL 导入失败：$e');
    }
  }

  Future<void> _importFromQrImage() async {
    try {
      const group = XTypeGroup(
        label: '书源二维码图片',
        extensions: ['png', 'jpg', 'jpeg', 'webp'],
        uniformTypeIdentifiers: [
          'public.png',
          'public.jpeg',
          'org.webmproject.webp',
          'public.image',
        ],
      );
      final file = await openFile(acceptedTypeGroups: [group]);
      if (file == null || !mounted) return;
      final list = await LegadoSourceIo.importFromQrImageFile(file.path);
      await _importList(list, '二维码图片');
    } catch (e) {
      _snack('二维码解析失败：$e');
    }
  }

  Future<void> _exportAllToClipboard() async {
    final targets = _filteredSources;
    if (targets.isEmpty) {
      _snack('当前列表没有可导出的书源');
      return;
    }
    final json = LegadoSourceIo.exportToJsonString(targets);
    await Clipboard.setData(ClipboardData(text: json));
    _snack('已复制 ${targets.length} 个书源 JSON 到剪贴板');
  }

  Future<void> _exportAllToFile() async {
    final targets = _filteredSources;
    if (targets.isEmpty) {
      _snack('当前列表没有可导出的书源');
      return;
    }
    try {
      final json = LegadoSourceIo.exportToJsonString(targets);
      final saved =
          await const AppMethodChannel(
            'fqapp/library_backup',
          ).invokeMethod<bool>('saveBackup', {
            'name': 'legado_sources.json',
            'bytes': Uint8List.fromList(utf8.encode(json)),
          }) ??
          false;
      if (!saved || !mounted) return;
      _snack('已导出 ${targets.length} 个书源 (.json)');
    } catch (e) {
      _snack('导出文件失败：$e');
    }
  }

  void _showQrExportDialog(LegadoBookSource source) {
    String payload;
    try {
      payload = LegadoSourceIo.buildQrPayload(source);
    } catch (e) {
      _snack(e.toString());
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${source.bookSourceName} · 二维码分享'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(
                data: payload,
                version: QrVersions.auto,
                size: 220,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '可截屏分享，并在其他设备通过「导入 → 二维码图片」识别导入。',
              style: Theme.of(ctx).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: payload));
              if (ctx.mounted) Navigator.pop(ctx);
              _snack('已同时复制书源 JSON 到剪贴板');
            },
            child: const Text('复制 JSON'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _runBatchValidation() async {
    final targets = _filteredSources;
    if (targets.isEmpty) {
      _snack('没有可校验的书源');
      return;
    }
    setState(() {
      _checking = true;
      _checkedCount = 0;
      _checkTotal = targets.length;
      _failedCount = 0;
      _statusBanner = null;
    });
    final validator =
        widget.validator ?? LegadoBookService.instance.validateSource;
    for (final src in targets) {
      if (!mounted) return;
      final res = await validator(src);
      await _store.recordCheckResult(res);
      if (!mounted) return;
      setState(() {
        _checkedCount++;
        if (!res.ok) _failedCount++;
      });
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _statusBanner =
          '批量校验完成：共 $_checkTotal 个，可用 ${_checkTotal - _failedCount} 个，失效 $_failedCount 个';
    });
  }

  Future<void> _editGroupDialog(LegadoBookSource source) async {
    final ctrl = TextEditingController(text: source.bookSourceGroup);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('编辑分组 · ${source.bookSourceName}'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '多个分组用逗号分隔，例如：精选,小说',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated == null) return;
    await _store.setGroup(source.bookSourceUrl, updated);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _filteredSources;
    final groups = <String>['全部', '已启用', '已禁用', ..._store.allGroups];
    if (!groups.contains(_selectedGroup)) {
      _selectedGroup = '全部';
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('Legado 书源（${_store.sources.length}）'),
        actions: [
          IconButton(
            tooltip: '批量校验失效源',
            onPressed: _checking ? null : _runBatchValidation,
            icon: const Icon(Icons.fact_check_outlined),
          ),
          AppPopupMenuButton<String>(
            tooltip: '导入书源',
            icon: const Icon(Icons.add),
            onSelected: (v) {
              if (v == 'file') _importFromFile();
              if (v == 'clipboard') _importFromClipboard();
              if (v == 'url') _importFromUrlDialog();
              if (v == 'qr') _importFromQrImage();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'file',
                child: AppMenuLabel(LucideIcons.folder_open, '本地文件导入 (.json)'),
              ),
              PopupMenuItem(
                value: 'clipboard',
                child: AppMenuLabel(
                  LucideIcons.clipboard_paste,
                  '剪贴板导入 (JSON / URL)',
                ),
              ),
              PopupMenuItem(
                value: 'url',
                child: AppMenuLabel(LucideIcons.link, '网络 URL 导入'),
              ),
              PopupMenuItem(
                value: 'qr',
                child: AppMenuLabel(LucideIcons.qr_code, '二维码图片导入'),
              ),
            ],
          ),
          AppPopupMenuButton<String>(
            tooltip: '更多操作',
            onSelected: (v) async {
              if (v == 'export_clipboard') {
                await _exportAllToClipboard();
              } else if (v == 'export_file') {
                await _exportAllToFile();
              } else if (v == 'disable_failed') {
                final n = await _store.disableFailedSources();
                _snack(n > 0 ? '已禁用 $n 个失效书源并归入「失效」分组' : '暂无已校验的失效书源');
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'export_clipboard',
                child: AppMenuLabel(LucideIcons.clipboard_copy, '导出当前列表到剪贴板'),
              ),
              PopupMenuItem(
                value: 'export_file',
                child: AppMenuLabel(LucideIcons.file_down, '导出当前列表为 JSON 文件'),
              ),
              PopupMenuItem(
                value: 'disable_failed',
                child: AppMenuLabel(LucideIcons.ban, '一键禁用失效源'),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_checking)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: _checkTotal > 0 ? _checkedCount / _checkTotal : null,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '正在批量校验书源：$_checkedCount / $_checkTotal（失效 $_failedCount）',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (_statusBanner != null)
            MaterialBanner(
              content: Text(_statusBanner!),
              actions: [
                if (_failedCount > 0)
                  TextButton(
                    onPressed: () async {
                      final n = await _store.disableFailedSources();
                      _snack('已禁用 $n 个失效书源');
                    },
                    child: const Text('禁用失效源'),
                  ),
                TextButton(
                  onPressed: () => setState(() => _statusBanner = null),
                  child: const Text('关闭'),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: '筛选书源名称、域名或分组',
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: groups.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final g = groups[i];
                return ChoiceChip(
                  label: Text(g),
                  selected: _selectedGroup == g,
                  onSelected: (_) => setState(() => _selectedGroup = g),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.library_books_outlined,
                            size: 48,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            '尚未导入 Legado JSON 书源\n点击右上角「+」通过文件、剪贴板、URL 或二维码图片导入',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: _importFromUrlDialog,
                                icon: const Icon(Icons.link),
                                label: const Text('网络 URL 导入'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _importFromClipboard,
                                icon: const Icon(Icons.content_paste),
                                label: const Text('剪贴板导入'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, idx) {
                      final src = items[idx];
                      final check = _store.checkResultOf(src.bookSourceUrl);
                      return Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      src.bookSourceName,
                                      style: Theme.of(
                                        ctx,
                                      ).textTheme.titleMedium,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (check != null)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: Chip(
                                        visualDensity: VisualDensity.compact,
                                        backgroundColor: check.ok
                                            ? Colors.green.withValues(
                                                alpha: 0.15,
                                              )
                                            : Colors.red.withValues(
                                                alpha: 0.15,
                                              ),
                                        label: Text(
                                          check.ok
                                              ? '可用 ${check.elapsedMs}ms'
                                              : '失效',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: check.ok
                                                ? Colors.green.shade800
                                                : Colors.red.shade800,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Switch(
                                    value: src.enabled,
                                    onChanged: (v) =>
                                        _store.setEnabled(src.bookSourceUrl, v),
                                  ),
                                ],
                              ),
                              Text(
                                '${src.bookSourceUrl} · ${src.typeLabel}'
                                '${src.bookSourceGroup.isEmpty ? '' : ' · ${src.bookSourceGroup}'}',
                                style: Theme.of(ctx).textTheme.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (check != null && !check.ok)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '校验失败（${check.stage}）：${check.message}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.red.shade700,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  TextButton.icon(
                                    onPressed: () => _editGroupDialog(src),
                                    icon: const Icon(
                                      Icons.label_outline,
                                      size: 16,
                                    ),
                                    label: const Text('分组'),
                                  ),
                                  TextButton.icon(
                                    onPressed: () => _showQrExportDialog(src),
                                    icon: const Icon(Icons.qr_code, size: 16),
                                    label: const Text('二维码'),
                                  ),
                                  AppPopupMenuButton<String>(
                                    tooltip: '书源操作',
                                    onSelected: (act) async {
                                      if (act == 'copy') {
                                        final j =
                                            LegadoSourceIo.exportToJsonString([
                                              src,
                                            ]);
                                        await Clipboard.setData(
                                          ClipboardData(text: j),
                                        );
                                        _snack(
                                          '已复制「${src.bookSourceName}」JSON',
                                        );
                                      } else if (act == 'clear_session') {
                                        await _store.clearSourceSession(
                                          src.sourceKey,
                                        );
                                        _snack(
                                          '已清除「${src.bookSourceName}」的独立 Cookie 与登录态',
                                        );
                                      } else if (act == 'delete') {
                                        await _store.remove(src.bookSourceUrl);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'copy',
                                        child: AppMenuLabel(
                                          LucideIcons.copy,
                                          '复制 JSON',
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'clear_session',
                                        child: AppMenuLabel(
                                          LucideIcons.eraser,
                                          '清除独立登录态与 Cookie',
                                          destructive: true,
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'delete',
                                        child: AppMenuLabel(
                                          LucideIcons.trash,
                                          '删除书源',
                                          destructive: true,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
