import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/txt_toc_rule.dart';
import '../services/app_theme_style.dart';
import '../services/platform_channel.dart';
import '../services/txt_toc_rule_store.dart';
import '../services/txt_toc_splitter.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Global management page for local TXT chapter-splitting rules (`txtTocRule`).
class TxtTocRulesPage extends StatefulWidget {
  const TxtTocRulesPage({super.key, this.store});
  final TxtTocRuleStore? store;

  @override
  State<TxtTocRulesPage> createState() => _TxtTocRulesPageState();
}

class _TxtTocRulesPageState extends State<TxtTocRulesPage> {
  static const _filesChannel = AppMethodChannel('fqapp/library_backup');

  TxtTocRuleStore get _store => widget.store ?? TxtTocRuleStore.instance;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onChanged);
    _load();
  }

  Future<void> _load() async {
    await _store.load();
    if (mounted) setState(() => _loading = false);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _commit(List<TxtTocRule> rules, {String? defaultRuleId}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _store.save(rules: rules, defaultRuleId: defaultRuleId);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '保存目录规则失败，请重试',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editRule([int? index]) async {
    final existing = index == null ? null : _store.rules[index];
    final edited = await showDialog<TxtTocRule>(
      context: context,
      builder: (_) => _TxtTocRuleEditorDialog(rule: existing),
    );
    if (edited == null || !mounted) return;
    final next = [..._store.rules];
    if (index == null) {
      next.add(edited);
    } else {
      next[index] = edited;
    }
    await _commit(next);
  }

  Future<void> _importMenu() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('导入 TXT 目录规则（Legado JSON）'),
        children: [
          SimpleDialogOption(
            key: const ValueKey('txt-toc-import-file'),
            onPressed: () => Navigator.pop(context, 'file'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.upload_file_outlined),
              title: Text('从 JSON 文件导入'),
            ),
          ),
          SimpleDialogOption(
            key: const ValueKey('txt-toc-import-paste'),
            onPressed: () => Navigator.pop(context, 'paste'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.content_paste_outlined),
              title: Text('粘贴 JSON 导入'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    String? rawText;
    if (choice == 'file') {
      try {
        final bytes = await _filesChannel.invokeMethod<Uint8List>(
          'openBackup',
          {'maxBytes': TxtTocRuleCodec.maxImportBytes},
        );
        if (bytes == null) return;
        rawText = utf8.decode(bytes);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('读取文件失败：$error')));
        }
        return;
      }
    } else {
      rawText = await showDialog<String>(
        context: context,
        builder: (_) => const _PasteTocJsonDialog(),
      );
    }
    if (rawText == null || !mounted) return;
    setState(() => _saving = true);
    try {
      final res = await _store.importLegadoJson(rawText);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '导入完成：新增 ${res.imported} 条，更新 ${res.updated} 条'
              '${res.skipped > 0 ? '，跳过 ${res.skipped} 条' : ''}',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '导入目录规则失败',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _exportMenu() async {
    final json = _store.exportLegadoJson();
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('导出 TXT 目录规则（txtTocRule.json）'),
        children: [
          SimpleDialogOption(
            key: const ValueKey('txt-toc-export-file'),
            onPressed: () => Navigator.pop(context, 'file'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.save_alt_outlined),
              title: Text('保存为 .json 文件'),
            ),
          ),
          SimpleDialogOption(
            key: const ValueKey('txt-toc-export-copy'),
            onPressed: () => Navigator.pop(context, 'copy'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_outlined),
              title: Text('复制 JSON 到剪贴板'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: json));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已复制 txtTocRule JSON')));
      }
      return;
    }
    try {
      final stamp = DateTime.now().toUtc().microsecondsSinceEpoch;
      final ok =
          await _filesChannel.invokeMethod<bool>('saveBackup', {
            'name': 'txtTocRule-$stamp.json',
            'bytes': Uint8List.fromList(utf8.encode(json)),
          }) ??
          false;
      if (ok && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已导出 txtTocRule.json')));
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.of(context) != AppThemeStyle.archive;
    final rules = _store.rules;
    final actions = classic
        ? <Widget>[
            IconButton(
              key: const ValueKey('txt-toc-import'),
              tooltip: '导入目录规则',
              onPressed: _saving ? null : _importMenu,
              icon: const Icon(LucideIcons.upload, size: 19),
            ),
            IconButton(
              key: const ValueKey('txt-toc-export'),
              tooltip: '导出目录规则',
              onPressed: _saving ? null : _exportMenu,
              icon: const Icon(LucideIcons.download, size: 19),
            ),
          ]
        : <Widget>[
            GlassIconButton(
              key: const ValueKey('txt-toc-import'),
              icon: CupertinoIcons.arrow_down_doc,
              label: '导入目录规则',
              onPressed: _saving ? null : _importMenu,
            ),
            const SizedBox(width: 6),
            GlassIconButton(
              key: const ValueKey('txt-toc-export'),
              icon: CupertinoIcons.share,
              label: '导出目录规则',
              onPressed: _saving ? null : _exportMenu,
            ),
          ];

    return SettingsArchivePage(
      title: '本地 TXT 目录规则',
      code: 'READER / TXT TOC RULES',
      actions: actions,
      classicBottomBar: classic
          ? SafeArea(
              top: false,
              child: Container(
                color: HomePalette.of(context).canvas,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SettingsAction(
                  key: const ValueKey('txt-toc-add'),
                  label: '新增自定义目录规则',
                  icon: LucideIcons.plus,
                  style: SettingsActionStyle.filled,
                  expand: true,
                  onPressed: _loading || _saving ? null : _editRule,
                ),
              ),
            )
          : null,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: classic ? 640 : 760),
                    child: ListView(
                      key: const ValueKey('txt-toc-rules-list'),
                      padding: classic
                          ? featurePadding(context)
                          : featurePadding(context).copyWith(
                              bottom:
                                  MediaQuery.paddingOf(context).bottom + 120,
                            ),
                      children: [
                        const SettingsHint(
                          '导入本地 TXT 时自动按已启用的规则切分章节；在阅读器目录菜单中可随时按任意规则无损重切。',
                        ),
                        const SizedBox(height: 12),
                        SettingsCard(
                          children: [
                            for (var i = 0; i < rules.length; i++)
                              _ruleRow(context, i, rules[i], classic: classic),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            key: const ValueKey('txt-toc-reset'),
                            onPressed: _saving ? null : _store.resetDefaults,
                            icon: const Icon(Icons.restore_outlined, size: 18),
                            label: const Text('恢复默认规则'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (!classic)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                        child: Center(
                          child: GlassPillButton(
                            key: const ValueKey('txt-toc-add'),
                            icon: CupertinoIcons.add,
                            label: '新增规则',
                            onPressed: _loading || _saving ? null : _editRule,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _ruleRow(
    BuildContext context,
    int index,
    TxtTocRule rule, {
    required bool classic,
  }) {
    final toggle = classic
        ? SettingsSwitch(
            value: rule.enable,
            semanticLabel: '${rule.name} 启用',
            onChanged: _saving
                ? null
                : (v) {
                    final next = [..._store.rules];
                    next[index] = rule.copyWith(enable: v);
                    _commit(next);
                  },
          )
        : GlassControls.toggle(
            context,
            value: rule.enable,
            semanticLabel: '${rule.name} 启用',
            onChanged: _saving
                ? null
                : (v) {
                    final next = [..._store.rules];
                    next[index] = rule.copyWith(enable: v);
                    _commit(next);
                  },
          );
    final subtitle = rule.example.isNotEmpty
        ? '示例：${rule.example}\n${rule.rule}'
        : rule.rule;
    return Column(
      children: [
        ListTile(
          key: ValueKey('txt-toc-rule-${rule.id}'),
          title: Text(rule.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!rule.builtIn)
                IconButton(
                  key: ValueKey('txt-toc-delete-${rule.id}'),
                  tooltip: '删除',
                  icon: const Icon(LucideIcons.trash, size: 17),
                  onPressed: _saving
                      ? null
                      : () => _commit([..._store.rules]..removeAt(index)),
                ),
              toggle,
            ],
          ),
          onTap: _saving ? null : () => _editRule(index),
        ),
        if (index + 1 < _store.rules.length) const Divider(height: 1),
      ],
    );
  }
}

class _TxtTocRuleEditorDialog extends StatefulWidget {
  const _TxtTocRuleEditorDialog({this.rule});
  final TxtTocRule? rule;

  @override
  State<_TxtTocRuleEditorDialog> createState() =>
      _TxtTocRuleEditorDialogState();
}

class _TxtTocRuleEditorDialogState extends State<_TxtTocRuleEditorDialog> {
  late final _name = TextEditingController(text: widget.rule?.name ?? '');
  late final _rule = TextEditingController(text: widget.rule?.rule ?? '');
  late final _example = TextEditingController(text: widget.rule?.example ?? '');
  bool _checking = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _rule.dispose();
    _example.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final candidate = TxtTocRule(
        id:
            widget.rule?.id ??
            'custom_toc_${DateTime.now().microsecondsSinceEpoch}',
        name: _name.text.trim(),
        rule: _rule.text.trim(),
        example: _example.text.trim(),
        serialNumber: widget.rule?.serialNumber ?? 0,
        enable: widget.rule?.enable ?? true,
        builtIn: widget.rule?.builtIn ?? false,
      );
      candidate.validateStructure();
      await TxtTocSplitter.validatePattern(candidate.rule);
      if (mounted) Navigator.pop(context, candidate);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException ? error.message : '正则语法无效',
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.rule == null ? '新增目录规则' : '编辑目录规则'),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('txt-toc-editor-name'),
              controller: _name,
              enabled: !_checking,
              decoration: const InputDecoration(labelText: '规则名称'),
            ),
            TextField(
              key: const ValueKey('txt-toc-editor-rule'),
              controller: _rule,
              enabled: !_checking,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '章节标题正则',
                helperText: r'支持 (?i)/(?m)/(?s) 与 \h；匹配整行标题',
              ),
            ),
            TextField(
              key: const ValueKey('txt-toc-editor-example'),
              controller: _example,
              enabled: !_checking,
              decoration: const InputDecoration(labelText: '示例标题（可选）'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (_checking) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _checking ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('txt-toc-editor-save'),
        onPressed: _checking ? null : _submit,
        child: const Text('保存'),
      ),
    ],
  );
}

class _PasteTocJsonDialog extends StatefulWidget {
  const _PasteTocJsonDialog();

  @override
  State<_PasteTocJsonDialog> createState() => _PasteTocJsonDialogState();
}

class _PasteTocJsonDialogState extends State<_PasteTocJsonDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('粘贴 txtTocRule JSON'),
    content: SizedBox(
      width: 460,
      child: TextField(
        key: const ValueKey('txt-toc-paste-input'),
        controller: _ctrl,
        maxLines: 8,
        decoration: const InputDecoration(
          hintText: r'[{"name":"自定义","rule":"^第.+章.*$","enable":true}]',
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('txt-toc-paste-confirm'),
        onPressed: () => Navigator.pop(context, _ctrl.text),
        child: const Text('导入'),
      ),
    ],
  );
}
