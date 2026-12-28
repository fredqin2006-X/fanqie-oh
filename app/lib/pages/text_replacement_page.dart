// 正文替换设置页（支持 Legado ReplaceRule 兼容导入导出、分组、作用域、标题/正文/朗读开关与跨段匹配）。
//
// Two presentations, one rule model. Classic restores the pre-#291
// `settingsAppBar` layout (`SettingsGroupCard` + `SettingsRow` + `SettingsSwitch`,
// full-width add button in the bottom bar); archive keeps the Wenku8 rev ebcd7f1
// surfaces (`ArchiveFeaturePage`, `ContentPanel`, `GlassTextButton`-style rows,
// floating `GlassPillButton`).

import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/text_replacement_rule.dart';
import '../services/app_theme_style.dart';
import '../services/chapter_text_formatter.dart';
import '../services/platform_capabilities.dart';
import '../services/platform_channel.dart';
import '../services/text_replacement_engine.dart';
import '../services/text_replacement_store.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_scroll_anchor.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

const _allGroupSentinel = '__all__';
const _ungroupedSentinel = '__ungrouped__';

class TextReplacementPage extends StatefulWidget {
  const TextReplacementPage({super.key, this.store});
  final TextReplacementStore? store;
  @override
  State<TextReplacementPage> createState() => _TextReplacementPageState();
}

class _TextReplacementPageState extends State<TextReplacementPage> {
  static const _filesChannel = AppMethodChannel('fqapp/library_backup');

  TextReplacementStore get _store =>
      widget.store ?? TextReplacementStore.instance;
  bool _loading = true;
  bool _saving = false;
  String _selectedGroup = _allGroupSentinel;
  String _query = '';
  final _searchCtrl = TextEditingController();

  /// One list for both presentations: the shell swaps around it, so the scroll
  /// position and the remembered section survive a style switch.
  final _scroll = ScrollController();
  late final _anchor = SettingsScrollAnchor(_scroll);

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_changed);
    _load();
  }

  Future<void> _load() async {
    await _store.load();
    if (mounted) setState(() => _loading = false);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.changes.removeListener(_changed);
    _searchCtrl.dispose();
    _anchor.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _save(List<TextReplacementRule> rules, {bool? enabled}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _store.save(
        enabled: enabled ?? _store.snapshot.enabled,
        rules: rules,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _update(List<TextReplacementRule> rules, {bool? enabled}) async {
    try {
      await _save(rules, enabled: enabled);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorText(error))));
      }
    }
  }

  Future<void> _edit([int? index]) async {
    final existing = index == null ? null : _store.snapshot.rules[index];
    final groups = _distinctGroups(_store.snapshot.rules);
    await showDialog<void>(
      context: context,
      builder: (_) => _RuleEditor(
        rule: existing,
        existingGroups: groups,
        onSave: (rule) async {
          final rules = [..._store.snapshot.rules];
          if (index == null) {
            rules.add(rule);
          } else {
            rules[index] = rule;
          }
          await _save(rules);
        },
      ),
    );
  }

  Future<void> _move(int index, int direction) async {
    final rules = [..._store.snapshot.rules];
    final target = index + direction;
    if (target < 0 || target >= rules.length) return;
    final rule = rules.removeAt(index);
    rules.insert(target, rule);
    await _update(rules);
  }

  Future<void> _showImportMenu() async {
    if (_saving) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        key: const ValueKey('replacement-import-dialog'),
        title: const Text('导入替换规则（兼容 Legado JSON）'),
        children: [
          SimpleDialogOption(
            key: const ValueKey('replacement-import-file'),
            onPressed: () => Navigator.pop(context, 'file'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.upload_file_outlined),
              title: Text('从 JSON 文件导入'),
              subtitle: Text('支持 Legado ReplaceRule 数组或本应用导出文件'),
            ),
          ),
          SimpleDialogOption(
            key: const ValueKey('replacement-import-paste'),
            onPressed: () => Navigator.pop(context, 'paste'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.content_paste_outlined),
              title: Text('粘贴 JSON 导入'),
              subtitle: Text('自动读取剪贴板或手动粘贴规则 JSON'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'file') {
      await _importFromFile();
    } else if (choice == 'paste') {
      await _importFromPaste();
    }
  }

  Future<void> _importFromFile() async {
    setState(() => _saving = true);
    try {
      final bytes = await _filesChannel.invokeMethod<Uint8List>('openBackup', {
        'maxBytes': TextReplacementCodec.maxImportBytes,
      });
      if (bytes == null || !mounted) return;
      final text = utf8.decode(bytes, allowMalformed: false);
      final outcome = await _store.importJson(text);
      if (!mounted) return;
      _showImportOutcome(outcome);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorText(error))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _importFromPaste() async {
    final result = await showDialog<({String text, bool replaceExisting})>(
      context: context,
      builder: (_) => const _PasteImportDialog(),
    );
    if (result == null || !mounted) return;
    setState(() => _saving = true);
    try {
      final outcome = await _store.importJson(
        result.text,
        replaceExisting: result.replaceExisting,
      );
      if (!mounted) return;
      _showImportOutcome(outcome);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorText(error))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showImportOutcome(({int imported, int updated, int skipped}) outcome) {
    final parts = <String>[
      if (outcome.imported > 0) '新增 ${outcome.imported} 条',
      if (outcome.updated > 0) '更新 ${outcome.updated} 条',
      if (outcome.skipped > 0) '跳过不兼容/无效 ${outcome.skipped} 条',
    ];
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('导入完成：${parts.join('，')}')));
  }

  Future<void> _showExportMenu() async {
    if (_saving || _store.snapshot.rules.isEmpty) return;
    final groupFilter = _selectedGroup == _allGroupSentinel
        ? null
        : (_selectedGroup == _ungroupedSentinel ? '' : _selectedGroup);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        key: const ValueKey('replacement-export-dialog'),
        title: Text(
          groupFilter == null
              ? '导出全部替换规则（Legado JSON）'
              : '导出当前分组规则（Legado JSON）',
        ),
        children: [
          SimpleDialogOption(
            key: const ValueKey('replacement-export-file'),
            onPressed: () => Navigator.pop(context, 'file'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.save_alt_outlined),
              title: Text('保存为 .json 文件'),
              subtitle: Text('标准 Legado ReplaceRule 数组格式'),
            ),
          ),
          SimpleDialogOption(
            key: const ValueKey('replacement-export-copy'),
            onPressed: () => Navigator.pop(context, 'copy'),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_outlined),
              title: Text('复制 JSON 到剪贴板'),
              subtitle: Text('可直接分享或导入到 Legado'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    final json = _store.exportLegadoJson(groupFilter: groupFilter);
    if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: json));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已复制 Legado JSON 到剪贴板')));
      }
      return;
    }
    setState(() => _saving = true);
    try {
      final stamp = DateTime.now().toUtc().microsecondsSinceEpoch;
      final saved =
          await _filesChannel.invokeMethod<bool>('saveBackup', {
            'name': 'replaceRule-$stamp.json',
            'bytes': Uint8List.fromList(utf8.encode(json)),
          }) ??
          false;
      if (saved && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已导出 Legado 替换规则文件 (.json)')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorText(error))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  List<String> _distinctGroups(List<TextReplacementRule> rules) {
    final seen = <String>{};
    final out = <String>[];
    for (final rule in rules) {
      if (rule.group.isNotEmpty && seen.add(rule.group)) {
        out.add(rule.group);
      }
    }
    return out;
  }

  List<int> _filteredIndices(List<TextReplacementRule> rules) {
    final q = _query.trim().toLowerCase();
    final indices = <int>[];
    for (var i = 0; i < rules.length; i++) {
      final rule = rules[i];
      if (_selectedGroup == _ungroupedSentinel && rule.group.isNotEmpty) {
        continue;
      }
      if (_selectedGroup != _allGroupSentinel &&
          _selectedGroup != _ungroupedSentinel &&
          rule.group != _selectedGroup) {
        continue;
      }
      if (q.isNotEmpty) {
        final haystack =
            '${rule.name}\n${rule.group}\n${rule.pattern}\n${rule.replacement}\n${rule.scope}'
                .toLowerCase();
        if (!haystack.contains(q)) continue;
      }
      indices.add(i);
    }
    return indices;
  }

  @override
  Widget build(BuildContext context) {
    final style = AppUiScope.of(context);
    final classic = style != AppThemeStyle.archive;
    _anchor.track(style);
    final snapshot = _store.snapshot;
    final groups = _distinctGroups(snapshot.rules);
    final hasUngrouped = snapshot.rules.any((r) => r.group.isEmpty);
    if (_selectedGroup != _allGroupSentinel &&
        _selectedGroup != _ungroupedSentinel &&
        !groups.contains(_selectedGroup)) {
      _selectedGroup = _allGroupSentinel;
    }
    final filtered = _filteredIndices(snapshot.rules);
    final headerActions = classic
        ? <Widget>[
            IconButton(
              key: const ValueKey('replacement-import'),
              tooltip: '导入替换规则',
              onPressed: _loading || _saving ? null : _showImportMenu,
              icon: const Icon(LucideIcons.upload, size: 19),
            ),
            IconButton(
              key: const ValueKey('replacement-export'),
              tooltip: '导出替换规则',
              onPressed: _loading || _saving || snapshot.rules.isEmpty
                  ? null
                  : _showExportMenu,
              icon: const Icon(LucideIcons.download, size: 19),
            ),
          ]
        : <Widget>[
            GlassIconButton(
              key: const ValueKey('replacement-import'),
              icon: CupertinoIcons.arrow_down_doc,
              label: '导入替换规则',
              onPressed: _loading || _saving ? null : _showImportMenu,
            ),
            const SizedBox(width: 6),
            GlassIconButton(
              key: const ValueKey('replacement-export'),
              icon: CupertinoIcons.share,
              label: '导出替换规则',
              onPressed: _loading || _saving || snapshot.rules.isEmpty
                  ? null
                  : _showExportMenu,
            ),
          ];

    final headerWidgets = <Widget>[
      KeyedSubtree(
        key: _anchor.keyFor('enabled'),
        child: SettingsCard(
          children: [
            SettingsToggleRow(
              key: const ValueKey('replacement-enabled'),
              icon: CupertinoIcons.textformat,
              title: '启用正文替换',
              description: snapshot.rules.isEmpty
                  ? '应用于所有小说，原始缓存保持不变'
                  : '共 ${snapshot.rules.length} 条规则，原始缓存保持不变',
              value: snapshot.enabled,
              onChanged: _saving
                  ? null
                  : (enabled) => _update(snapshot.rules, enabled: enabled),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      SettingsHint(
        supportsSystemTts
            ? '支持 Legado ReplaceRule JSON 导入导出、分组、作用域、标题/正文/朗读开关及跨段匹配。'
                  '修改规则会停止当前系统朗读。'
            : '支持 Legado ReplaceRule JSON 导入导出、分组、作用域、标题/正文开关及跨段匹配。',
      ),
      if (_store.warning case final warning?) ...[
        const SizedBox(height: 8),
        SettingsHint(warning, emphasis: true),
      ],
      if (snapshot.rules.isNotEmpty) ...[
        const SizedBox(height: 12),
        if (groups.isNotEmpty)
          SingleChildScrollView(
            key: const ValueKey('replacement-group-filter'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ChoiceChip(
                  label: Text('全部 (${snapshot.rules.length})'),
                  selected: _selectedGroup == _allGroupSentinel,
                  onSelected: (_) =>
                      setState(() => _selectedGroup = _allGroupSentinel),
                ),
                for (final g in groups) ...[
                  const SizedBox(width: 8),
                  ChoiceChip(
                    key: ValueKey('replacement-group-$g'),
                    label: Text(g),
                    selected: _selectedGroup == g,
                    onSelected: (_) => setState(() => _selectedGroup = g),
                  ),
                ],
                if (hasUngrouped) ...[
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('未分组'),
                    selected: _selectedGroup == _ungroupedSentinel,
                    onSelected: (_) =>
                        setState(() => _selectedGroup = _ungroupedSentinel),
                  ),
                ],
              ],
            ),
          ),
        if (groups.isNotEmpty) const SizedBox(height: 8),
        TextField(
          key: const ValueKey('replacement-search'),
          controller: _searchCtrl,
          decoration: InputDecoration(
            hintText: '搜索规则名称、分组、匹配内容或作用域',
            prefixIcon: const Icon(Icons.search, size: 18),
            isDense: true,
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空搜索',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                  ),
          ),
          onChanged: (value) => setState(() => _query = value),
        ),
      ],
      const SizedBox(height: 12),
    ];

    final listPadding = classic
        ? featurePadding(context)
        : featurePadding(
            context,
          ).copyWith(bottom: MediaQuery.paddingOf(context).bottom + 120);

    return SettingsArchivePage(
      title: '正文替换',
      code: 'SYSTEM / TEXT REPLACEMENT',
      actions: headerActions,
      // Classic pins the add button to the bottom edge like the pre-#291 page;
      // the archive keeps the floating pill inside the body.
      classicBottomBar: classic ? _classicAddBar(context) : null,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: classic ? 640 : 760),
                    child: CustomScrollView(
                      key: const ValueKey('text-replacement-list'),
                      controller: _scroll,
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            listPadding.left,
                            listPadding.top,
                            listPadding.right,
                            0,
                          ),
                          sliver: SliverList.list(children: headerWidgets),
                        ),
                        if (snapshot.rules.isEmpty)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              listPadding.left,
                              0,
                              listPadding.right,
                              listPadding.bottom,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: KeyedSubtree(
                                key: _anchor.keyFor('rules'),
                                child: const SettingsNotice(
                                  icon: CupertinoIcons.doc_text,
                                  classicIcon: LucideIcons.file_text,
                                  title: '还没有替换规则',
                                  message:
                                      '点击下方「添加规则」新增一条，或点击右上角导入 Legado JSON。',
                                ),
                              ),
                            ),
                          )
                        else if (filtered.isEmpty)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              listPadding.left,
                              0,
                              listPadding.right,
                              listPadding.bottom,
                            ),
                            sliver: const SliverToBoxAdapter(
                              child: SettingsNotice(
                                icon: CupertinoIcons.search,
                                classicIcon: LucideIcons.search,
                                title: '没有匹配的规则',
                                message: '换个关键词或切换全部分组试试。',
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              listPadding.left,
                              0,
                              listPadding.right,
                              listPadding.bottom,
                            ),
                            sliver: SliverList.builder(
                              itemCount: filtered.length,
                              itemBuilder: (context, pos) {
                                final originalIndex = filtered[pos];
                                final rule = snapshot.rules[originalIndex];
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: SettingsCard(
                                    children: [
                                      KeyedSubtree(
                                        key: _anchor.keyFor('rule-${rule.id}'),
                                        child: _ruleBlock(
                                          originalIndex,
                                          rule,
                                          classic: classic,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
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
                            key: const ValueKey('replacement-add'),
                            icon: CupertinoIcons.add,
                            label: '添加规则',
                            onPressed: _loading || _saving ? null : _edit,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  /// Classic fixed action bar (pre-#291 layout). The archive keeps the pill.
  Widget _classicAddBar(BuildContext context) {
    final palette = HomePalette.of(context);
    return SafeArea(
      top: false,
      child: Container(
        color: palette.canvas,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: SettingsAction(
          key: const ValueKey('replacement-add'),
          label: '添加规则',
          icon: LucideIcons.plus,
          style: SettingsActionStyle.filled,
          expand: true,
          onPressed: _loading || _saving ? null : _edit,
        ),
      ),
    );
  }

  String _ruleMetaSummary(TextReplacementRule rule) {
    final tags = <String>[
      if (rule.group.isNotEmpty) '分组:${rule.group}',
      if (rule.isRegex) '正则' else '普通文本',
      if (rule.scopeTitle) '标题',
      if (rule.scopeContent) '正文',
      if (rule.scopeTts) '朗读',
      if (rule.crossParagraph) '跨段',
      if (rule.scope.isNotEmpty) '作用:${rule.scope}',
      if (rule.excludeScope.isNotEmpty) '排除:${rule.excludeScope}',
    ];
    final targetText = rule.replacement.isEmpty
        ? '（删除）'
        : rule.replacement.replaceAll('\n', '↵');
    return '${tags.join(' · ')}\n${rule.pattern} → $targetText';
  }

  Widget _ruleBlock(int i, TextReplacementRule rule, {required bool classic}) {
    final palette = HomePalette.of(context);
    final enabledToggle = classic
        ? SettingsSwitch(
            value: rule.enabled,
            semanticLabel: '第 ${i + 1} 条规则启用',
            onChanged: _saving
                ? null
                : (value) => _updateRule(i, rule, enabled: value),
          )
        : GlassControls.toggle(
            context,
            value: rule.enabled,
            semanticLabel: '第 ${i + 1} 条规则启用',
            onChanged: _saving
                ? null
                : (value) => _updateRule(i, rule, enabled: value),
          );
    final actions = classic
        ? Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                key: ValueKey('replacement-up-$i'),
                tooltip: '上移',
                color: palette.muted,
                onPressed: _saving || i == 0 ? null : () => _move(i, -1),
                icon: const Icon(LucideIcons.arrow_up, size: 18),
              ),
              IconButton(
                key: ValueKey('replacement-down-$i'),
                tooltip: '下移',
                color: palette.muted,
                onPressed: _saving || i == _store.snapshot.rules.length - 1
                    ? null
                    : () => _move(i, 1),
                icon: const Icon(LucideIcons.arrow_down, size: 18),
              ),
              IconButton(
                key: ValueKey('replacement-delete-$i'),
                tooltip: '删除',
                color: palette.muted,
                onPressed: _saving
                    ? null
                    : () => _update([..._store.snapshot.rules]..removeAt(i)),
                icon: const Icon(LucideIcons.trash, size: 18),
              ),
            ],
          )
        : Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              GlassIconButton(
                key: ValueKey('replacement-up-$i'),
                icon: CupertinoIcons.chevron_up,
                label: '上移',
                onPressed: _saving || i == 0 ? null : () => _move(i, -1),
              ),
              const SizedBox(width: 4),
              GlassIconButton(
                key: ValueKey('replacement-down-$i'),
                icon: CupertinoIcons.chevron_down,
                label: '下移',
                onPressed: _saving || i == _store.snapshot.rules.length - 1
                    ? null
                    : () => _move(i, 1),
              ),
              const SizedBox(width: 4),
              GlassIconButton(
                key: ValueKey('replacement-delete-$i'),
                icon: CupertinoIcons.trash,
                label: '删除',
                onPressed: _saving
                    ? null
                    : () => _update([..._store.snapshot.rules]..removeAt(i)),
              ),
            ],
          );
    final subtitle = _ruleMetaSummary(rule);
    if (classic) {
      return Column(
        children: [
          SettingsRow(
            key: ValueKey('replacement-edit-$i'),
            title: rule.displayName,
            subtitle: subtitle,
            trailing: enabledToggle,
            onTap: _saving ? null : () => _edit(i),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: actions,
          ),
        ],
      );
    }
    return Column(
      children: [
        JellyTapSurface(
          key: ValueKey('replacement-edit-$i'),
          onTap: _saving ? null : () => _edit(i),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        rule.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 5),
                      AppText(
                        subtitle,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                enabledToggle,
              ],
            ),
          ),
        ),
        actions,
      ],
    );
  }

  /// Toggle one rule's enabled flag while preserving all Legado/fqapp fields.
  void _updateRule(
    int index,
    TextReplacementRule rule, {
    required bool enabled,
  }) {
    final rules = [..._store.snapshot.rules];
    rules[index] = rule.copyWith(enabled: enabled);
    _update(rules);
  }
}

String _errorText(Object error) =>
    error is FormatException ? error.message : '替换规则保存失败，请重试';

class _PasteImportDialog extends StatefulWidget {
  const _PasteImportDialog();

  @override
  State<_PasteImportDialog> createState() => _PasteImportDialogState();
}

class _PasteImportDialogState extends State<_PasteImportDialog> {
  final _ctrl = TextEditingController();
  bool _replaceExisting = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final text = clip?.text;
      if (text != null && text.isNotEmpty && mounted) {
        setState(() => _ctrl.text = text);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('粘贴替换规则 JSON'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('replacement-import-json-input'),
              controller: _ctrl,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: 'Legado ReplaceRule JSON 数组或单条规则',
                hintText: '[{"name":"去广告","pattern":"...","replacement":""}]',
                alignLabelWithHint: true,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('replacement-import-read-clipboard'),
                onPressed: _pasteClipboard,
                icon: const Icon(Icons.content_paste_outlined, size: 16),
                label: const Text('从剪贴板粘贴'),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _replaceExisting,
              onChanged: (v) => setState(() => _replaceExisting = v ?? false),
              title: const Text('覆盖现有规则（默认增量合并）'),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('replacement-import-confirm'),
        onPressed: () => Navigator.pop(context, (
          text: _ctrl.text,
          replaceExisting: _replaceExisting,
        )),
        child: const Text('导入'),
      ),
    ],
  );
}

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    this.rule,
    required this.existingGroups,
    required this.onSave,
  });
  final TextReplacementRule? rule;
  final List<String> existingGroups;
  final Future<void> Function(TextReplacementRule) onSave;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  late final _name = TextEditingController(text: widget.rule?.name ?? '');
  late final _group = TextEditingController(text: widget.rule?.group ?? '');
  late final _pattern = TextEditingController(text: widget.rule?.pattern ?? '');
  late final _value = TextEditingController(
    text: widget.rule?.replacement ?? '',
  );
  late final _scope = TextEditingController(text: widget.rule?.scope ?? '');
  late final _excludeScope = TextEditingController(
    text: widget.rule?.excludeScope ?? '',
  );
  late final _timeout = TextEditingController(
    text:
        '${widget.rule?.timeoutMillisecond ?? TextReplacementRule.defaultTimeoutMillisecond}',
  );
  final _sample = TextEditingController();
  late bool _regex = widget.rule?.isRegex ?? false;
  late bool _scopeTitle = widget.rule?.scopeTitle ?? false;
  late bool _scopeContent = widget.rule?.scopeContent ?? true;
  late bool _scopeTts = widget.rule?.scopeTts ?? true;
  late bool _crossParagraph = widget.rule?.crossParagraph ?? false;
  late bool _advancedExpanded =
      (widget.rule?.name.isNotEmpty ?? false) ||
      (widget.rule?.group.isNotEmpty ?? false) ||
      (widget.rule?.scope.isNotEmpty ?? false) ||
      (widget.rule?.excludeScope.isNotEmpty ?? false);
  late final String _id =
      widget.rule?.id ?? DateTime.now().microsecondsSinceEpoch.toString();
  bool _busy = false;
  String? _error, _preview;
  TextReplacementCancellation? _cancellation;

  TextReplacementRule get _rule {
    final parsedTimeout =
        int.tryParse(_timeout.text.trim()) ??
        TextReplacementRule.defaultTimeoutMillisecond;
    return TextReplacementRule(
      id: _id,
      name: _name.text.trim(),
      group: _group.text.trim(),
      pattern: _pattern.text,
      replacement: _value.text,
      scope: _scope.text.trim(),
      excludeScope: _excludeScope.text.trim(),
      scopeTitle: _scopeTitle,
      scopeContent: _scopeContent,
      scopeTts: _scopeTts,
      crossParagraph: _crossParagraph,
      isRegex: _regex,
      enabled: widget.rule?.enabled ?? true,
      timeoutMillisecond: parsedTimeout.clamp(
        TextReplacementRule.minTimeoutMillisecond,
        TextReplacementRule.maxTimeoutMillisecond,
      ),
      order: widget.rule?.order ?? 0,
    );
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    _name.dispose();
    _group.dispose();
    _pattern.dispose();
    _value.dispose();
    _scope.dispose();
    _excludeScope.dispose();
    _timeout.dispose();
    _sample.dispose();
    super.dispose();
  }

  Future<void> _run({required bool preview}) async {
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final rule = _rule;
      await TextReplacementEngine.instance.validateRule(rule);
      if (!mounted) return;
      if (preview) {
        _cancellation = TextReplacementCancellation();
        final previewRule = rule.copyWith(
          enabled: true,
          scope: '',
          excludeScope: '',
          scopeContent: true,
        );
        final result = await TextReplacementEngine.instance.transform(
          source: ChapterContent.fromPlainText(_sample.text),
          chapterTitle: '',
          snapshot: TextReplacementSnapshot(
            enabled: true,
            rules: [previewRule],
          ),
          cancellation: _cancellation,
          includeTitle: false,
        );
        if (result.error != null) throw FormatException(result.error!);
        if (mounted) {
          final lines = result.content.blocks
              .whereType<ChapterParagraph>()
              .map((p) => p.text)
              .where((line) => !rule.crossParagraph || line.isNotEmpty)
              .join('\n');
          setState(() => _preview = lines);
        }
      } else {
        await widget.onSave(rule);
        if (mounted) Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.rule == null ? '添加规则' : '编辑规则'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('replacement-pattern'),
              controller: _pattern,
              enabled: !_busy,
              maxLength: 2048,
              decoration: const InputDecoration(labelText: '匹配内容'),
            ),
            TextField(
              key: const ValueKey('replacement-value'),
              controller: _value,
              enabled: !_busy,
              maxLines: _crossParagraph ? 3 : 1,
              maxLength: 2048,
              decoration: InputDecoration(
                labelText: '替换内容',
                helperText: _crossParagraph ? '留空表示删除；跨段模式支持换行' : '留空表示删除匹配文字',
              ),
            ),
            _toggleRow(
              context,
              key: const ValueKey('replacement-toggle-regex'),
              label: '使用正则表达式',
              value: _regex,
              onChanged: (v) => setState(() => _regex = v),
            ),
            if (_regex)
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  r'支持 Dart 正则与 (?i)/(?m)/(?s) 前导标志，替换支持 $0…$99 和 $$。',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                FilterChip(
                  key: const ValueKey('replacement-toggle-title'),
                  label: const Text('标题'),
                  selected: _scopeTitle,
                  onSelected: _busy
                      ? null
                      : (v) => setState(() => _scopeTitle = v),
                ),
                FilterChip(
                  key: const ValueKey('replacement-toggle-content'),
                  label: const Text('正文'),
                  selected: _scopeContent,
                  onSelected: _busy
                      ? null
                      : (v) => setState(() => _scopeContent = v),
                ),
                FilterChip(
                  key: const ValueKey('replacement-toggle-tts'),
                  label: const Text('朗读'),
                  selected: _scopeTts,
                  onSelected: _busy
                      ? null
                      : (v) => setState(() => _scopeTts = v),
                ),
                FilterChip(
                  key: const ValueKey('replacement-toggle-cross'),
                  label: const Text('跨段'),
                  selected: _crossParagraph,
                  onSelected: _busy
                      ? null
                      : (v) => setState(() => _crossParagraph = v),
                ),
              ],
            ),
            TextField(
              controller: _sample,
              enabled: !_busy,
              maxLines: 3,
              maxLength: 10000,
              decoration: const InputDecoration(labelText: '测试文本'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _run(preview: true),
              child: const Text('预览本条规则'),
            ),
            if (_preview != null)
              SelectableText(_preview!.isEmpty ? '（替换结果为空）' : _preview!),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(
                  color: AppUiScope.isClassic(context)
                      ? HomePalette.of(context).accentText
                      : Theme.of(context).colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            TextButton.icon(
              key: const ValueKey('replacement-advanced-toggle'),
              onPressed: () =>
                  setState(() => _advancedExpanded = !_advancedExpanded),
              icon: Icon(
                _advancedExpanded ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: const Text('名称、分组与作用域设置'),
            ),
            if (_advancedExpanded) ...[
              TextField(
                key: const ValueKey('replacement-name'),
                controller: _name,
                enabled: !_busy,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: '规则名称（可选）',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('replacement-group'),
                controller: _group,
                enabled: !_busy,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: '分组（可选，如 净化 / 错别字）',
                  counterText: '',
                ),
              ),
              if (widget.existingGroups.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final g in widget.existingGroups.take(8))
                      ActionChip(
                        label: Text(g, style: const TextStyle(fontSize: 12)),
                        onPressed: _busy
                            ? null
                            : () => setState(() => _group.text = g),
                      ),
                  ],
                ),
              ],
              TextField(
                key: const ValueKey('replacement-scope'),
                controller: _scope,
                enabled: !_busy,
                decoration: const InputDecoration(
                  labelText: '作用范围（可选）',
                  helperText: '留空对全部书籍生效；多个书名/ID/来源用逗号分隔',
                ),
              ),
              TextField(
                key: const ValueKey('replacement-exclude-scope'),
                controller: _excludeScope,
                enabled: !_busy,
                decoration: const InputDecoration(
                  labelText: '排除范围（可选）',
                  helperText: '命中排除范围的书籍跳过本条规则',
                ),
              ),
              TextField(
                key: const ValueKey('replacement-timeout'),
                controller: _timeout,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '超时时间（毫秒，100–30000）',
                ),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _run(preview: false),
        child: const Text('保存'),
      ),
    ],
  );

  Widget _toggleRow(
    BuildContext context, {
    Key? key,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final classic = AppUiScope.isClassic(context);
    final handler = _busy ? null : onChanged;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: classic
                    ? HomePalette.of(context).ink
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          if (classic)
            SettingsSwitch(
              key: key,
              value: value,
              semanticLabel: label,
              onChanged: handler,
            )
          else
            GlassControls.toggle(
              context,
              key: key,
              value: value,
              semanticLabel: label,
              onChanged: handler,
            ),
        ],
      ),
    );
  }
}
