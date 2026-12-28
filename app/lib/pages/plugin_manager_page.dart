import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../widgets/app_popup_menu.dart';
import '../services/plugin_manager.dart';
import 'plugin_discover_page.dart';
import 'plugin_novel_pages.dart';

typedef PluginZipPicker =
    Future<XFile?> Function({List<XTypeGroup> acceptedTypeGroups});

class PluginManagerPage extends StatefulWidget {
  const PluginManagerPage({super.key, this.pickZipFile});

  final PluginZipPicker? pickZipFile;

  @override
  State<PluginManagerPage> createState() => _PluginManagerPageState();
}

class _PluginManagerPageState extends State<PluginManagerPage> {
  final _manager = PluginManager.instance;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onChanged);
    _manager.init();
  }

  @override
  void dispose() {
    _manager.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickAndImportZip() async {
    const group = XTypeGroup(
      label: 'ZIP 插件包',
      extensions: ['zip'],
      uniformTypeIdentifiers: ['public.zip-archive', 'com.pkware.zip-archive'],
    );
    final XFile? file;
    try {
      file = await (widget.pickZipFile ?? openFile)(
        acceptedTypeGroups: const [group],
      );
    } on MissingPluginException {
      _reportPickerFailure('当前运行环境不支持系统文件选择器，请确认平台支持后重试。');
      return;
    } on PlatformException catch (e) {
      final detail = e.message?.trim();
      _reportPickerFailure(
        detail != null && detail.isNotEmpty
            ? '无法打开文件选择器：$detail'
            : '无法打开文件选择器（可能缺少存储权限或系统服务异常），请重试。',
      );
      return;
    } catch (e) {
      _reportPickerFailure('无法打开文件选择器：$e');
      return;
    }
    if (file == null || !mounted) return;
    await _inspectAndConfirmInstall(file.path);
  }

  void _reportPickerFailure(String message) {
    if (!mounted) return;
    setState(() => _statusMessage = message);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(label: '重试', onPressed: _pickAndImportZip),
        ),
      );
  }

  Future<void> _inspectAndConfirmInstall(String zipPath) async {
    PluginInspection inspection;
    try {
      inspection = _manager.inspectZip(zipPath);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().contains('Permission denied')
          ? '无法读取该路径（系统存储权限受限），请通过系统文件选择器「导入 ZIP」选择文件。'
          : 'ZIP 校验失败：$e';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      return;
    }

    if (!mounted) return;
    final existing = _manager.findById(inspection.id);
    final isUpgrade = existing != null;
    final isDowngrade =
        existing != null &&
        comparePluginSemver(inspection.version, existing.version) < 0;
    final publisherChanged =
        existing != null && existing.publisher != inspection.publisher;

    final dialogTitle = isDowngrade
        ? (inspection.isOfficial ? '覆盖降级官方书源插件' : '覆盖降级第三方插件警告')
        : isUpgrade
        ? (inspection.isOfficial ? '覆盖升级官方书源插件' : '覆盖升级第三方插件警告')
        : (inspection.isOfficial ? '安装官方书源插件' : '安装第三方书源插件警告');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(dialogTitle),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isUpgrade
                    ? '${inspection.name}  v${existing.version} → v${inspection.version}'
                    : '${inspection.name}  v${inspection.version}',
              ),
              const SizedBox(height: 4),
              Text(
                'ID：${inspection.id}\n作者：${inspection.author}\n出品标识：${inspection.isOfficial ? "官方出品" : "第三方插件（非官方签名）"}',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              if (isUpgrade) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (isDowngrade ? Colors.orange : Colors.blue)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    isDowngrade
                        ? '注意：导入包版本（v${inspection.version}）低于当前版本（v${existing.version}），将覆盖降级并保留隔离私有存储、启用状态与书源设置。'
                        : '将覆盖更新插件包，保留现有隔离私有存储、启用状态与书源设置。',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
              if (publisherChanged) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.12),
                    border: Border.all(color: Colors.red),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '注意：发布者标识变更（${existing.publisher} → ${inspection.publisher}），新版本将启用独立的隔离存储命名空间。',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (!inspection.isOfficial)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '该插件来自第三方，未持有官方出品签名。请确认来源可信后再安装。',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              if (inspection.usesSignedRequests) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.deepOrange.withValues(alpha: 0.15),
                    border: Border.all(color: Colors.deepOrange),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '【核心代签请求能力声明】\n该插件申请通过核心代签访问以下域名：\n${inspection.signedRequestHosts.join("、")}\n核心仅代为注入签名并执行独立限频，不向插件暴露算法或设备标识。',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                '声明能力：${inspection.capabilities.join(", ")}\n普通网络域名：${inspection.httpHosts.isEmpty ? "无" : inspection.httpHosts.join(", ")}\n私有存储：${inspection.storage ? "是" : "否"}',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              isDowngrade ? '确认覆盖降级' : (isUpgrade ? '确认覆盖升级' : '已知晓风险，确认安装'),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      final installed = await _manager.installZip(zipPath);
      if (!mounted) return;
      setState(
        () => _statusMessage = isDowngrade
            ? '已覆盖降级：${installed.name} v${existing.version} → v${installed.version}（数据与设置已保留）'
            : isUpgrade
            ? '已覆盖升级：${installed.name} v${existing.version} → v${installed.version}（数据与设置已保留）'
            : '已安装并启用：${installed.name} v${installed.version}',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('安装失败：$e')));
    }
  }

  void _showLogs(InstalledPlugin plugin) {
    final logs = _manager.getLogs(plugin.id);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${plugin.name} 运行日志'),
        content: SizedBox(
          width: double.maxFinite,
          child: logs.isEmpty
              ? const Text('暂无日志（调用一次插件后会记录）')
              : SingleChildScrollView(
                  child: Text(
                    logs.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showIsolationSelfCheck(InstalledPlugin plugin) {
    final res = _manager.verifyStorageIsolation(plugin);
    final ok = res['ok'] == true;
    String shortHash(Object? raw) {
      final s = (raw ?? '').toString();
      return s.length > 12 ? s.substring(0, 12) : s;
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ok ? '隔离存储与会话自检：通过' : '隔离存储自检异常'),
        content: SingleChildScrollView(
          child: Text(
            ok
                ? '书源：${plugin.name}\n'
                      '发布者：${plugin.publisherTrustLabel} (${plugin.publisher})\n'
                      '命名空间：${shortHash(res['selfNamespace'])}...\n\n'
                      '1. 本插件读写探针值：命中 (${res['selfValue']})\n'
                      '2. 同书源 ID 不同发布者（${shortHash(res['diffPublisherNamespace'])}...）读取：null（无串扰）\n'
                      '3. 同发布者不同书源 ID（${shortHash(res['diffSourceNamespace'])}...）读取：null（无串扰）\n'
                      '4. 宿主番茄真实账号登录态：完全隔离，未接触'
                : '自检失败：${res['error'] ?? res}',
            style: const TextStyle(fontSize: 13),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final plugins = _manager.plugins;
    return Scaffold(
      appBar: AppBar(
        title: const Text('书源插件'),
        actions: [
          TextButton.icon(
            onPressed: _pickAndImportZip,
            icon: const Icon(Icons.add),
            label: const Text('导入 ZIP'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_statusMessage != null)
            MaterialBanner(
              content: Text(_statusMessage!),
              actions: [
                TextButton(
                  onPressed: _pickAndImportZip,
                  child: const Text('重试导入'),
                ),
                TextButton(
                  onPressed: () => setState(() => _statusMessage = null),
                  child: const Text('知道了'),
                ),
              ],
            ),
          Expanded(
            child: plugins.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        '尚未安装书源插件\n默认书源无需插件即可使用。如需其他书源，点击右上角「导入 ZIP」。',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: plugins.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final item = plugins[i];
                      final corrupted = _manager.isPluginCorrupted(item);
                      final cs = Theme.of(ctx).colorScheme;
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${item.name}  v${item.version}',
                                      style: Theme.of(
                                        ctx,
                                      ).textTheme.titleMedium,
                                    ),
                                  ),
                                  if (corrupted) ...[
                                    Chip(
                                      label: Text(
                                        '文件损坏',
                                        style: TextStyle(
                                          color: cs.onErrorContainer,
                                        ),
                                      ),
                                      backgroundColor: cs.errorContainer,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  Chip(
                                    label: Text(item.publisherTrustLabel),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  Switch(
                                    value: item.enabled,
                                    onChanged: (v) =>
                                        _manager.setEnabled(item.id, v),
                                  ),
                                ],
                              ),
                              Text(
                                '${item.id} · ${item.author}\n隔离命名空间：${item.storageNamespaceKey}',
                                style: Theme.of(ctx).textTheme.bodySmall,
                              ),
                              if (corrupted)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    '检测到插件文件缺失或校验异常，请重新「导入 ZIP」覆盖修复或卸载。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cs.error,
                                    ),
                                  ),
                                ),
                              if (item.signedRequestHosts.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '核心代签域名：${item.signedRequestHosts.join(", ")}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.deepOrange,
                                    ),
                                  ),
                                ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (!corrupted &&
                                      item.enabled &&
                                      item.supportsDiscover)
                                    FilledButton.tonal(
                                      onPressed: () {
                                        Navigator.of(ctx).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) => PluginDiscoverPage(
                                              plugin: item,
                                            ),
                                          ),
                                        );
                                      },
                                      child: const Text('打开题材发现'),
                                    ),
                                  if (!corrupted &&
                                      item.enabled &&
                                      item.supportsNovelFullChain)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: FilledButton.tonal(
                                        onPressed: () {
                                          Navigator.of(ctx).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) =>
                                                  PluginNovelSearchPage(
                                                    plugin: item,
                                                  ),
                                            ),
                                          );
                                        },
                                        child: const Text('打开小说搜索'),
                                      ),
                                    ),
                                  const SizedBox(width: 4),
                                  AppPopupMenuButton<String>(
                                    tooltip: '更多操作',
                                    onSelected: (action) {
                                      if (action == 'logs') {
                                        _showLogs(item);
                                      } else if (action == 'sandbox_check') {
                                        _manager.runSandboxSelfCheck(item);
                                        _showLogs(item);
                                      } else if (action == 'isolation_check') {
                                        _showIsolationSelfCheck(item);
                                      } else if (action == 'clear_private') {
                                        final cleared = _manager
                                            .clearPrivateData(item);
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              cleared
                                                  ? '已清除「${item.name}」的私有存储与会话'
                                                  : '私有存储目录暂无数据或宿主未就绪',
                                            ),
                                          ),
                                        );
                                      } else if (action == 'uninstall') {
                                        _manager.uninstall(item.id);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'logs',
                                        child: AppMenuLabel(
                                          LucideIcons.scroll_text,
                                          '查看运行日志',
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'isolation_check',
                                        child: AppMenuLabel(
                                          LucideIcons.shield_check,
                                          '调试：隔离存储与会话自检',
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'clear_private',
                                        child: AppMenuLabel(
                                          LucideIcons.eraser,
                                          '清除私有数据与会话',
                                          destructive: true,
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'sandbox_check',
                                        child: AppMenuLabel(
                                          LucideIcons.shield,
                                          '调试：运行沙箱拦截自检',
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'uninstall',
                                        child: AppMenuLabel(
                                          LucideIcons.package_minus,
                                          '卸载插件',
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
