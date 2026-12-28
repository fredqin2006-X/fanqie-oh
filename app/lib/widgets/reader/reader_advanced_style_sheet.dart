import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/app_theme.dart';
import '../../services/platform_channel.dart';
import '../../services/reader_device.dart';
import '../../services/reader_highlight_rules.dart';
import '../../services/reader_preferences.dart';
import '../system_insets_scope.dart';
import 'reader_configurable_tips.dart';
import 'reader_rule_rendering.dart';
import 'reader_theme.dart';
import 'settings/reader_settings_widgets.dart';
import 'settings/reader_text_color_picker.dart';

Future<void> showReaderAdvancedStyleSheet(
  BuildContext context, {
  required ReaderPreferences preferences,
  required ValueChanged<ReaderPreferences> onChanged,
  required Future<ReaderBackgroundImage?> Function() onPickImage,
  required Future<ReaderFont?> Function() onPickFont,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (_) => RawSystemInsets(
    child: _AdvancedStyleSheet(
      preferences: preferences,
      onChanged: onChanged,
      onPickImage: onPickImage,
      onPickFont: onPickFont,
    ),
  ),
);

class _AdvancedStyleSheet extends StatefulWidget {
  const _AdvancedStyleSheet({
    required this.preferences,
    required this.onChanged,
    required this.onPickImage,
    required this.onPickFont,
  });
  final ReaderPreferences preferences;
  final ValueChanged<ReaderPreferences> onChanged;
  final Future<ReaderBackgroundImage?> Function() onPickImage;
  final Future<ReaderFont?> Function() onPickFont;
  @override
  State<_AdvancedStyleSheet> createState() => _AdvancedStyleSheetState();
}

class _AdvancedStyleSheetState extends State<_AdvancedStyleSheet> {
  late ReaderPreferences _preferences = widget.preferences;
  final _store = ReaderHighlightRuleStore.instance;
  bool _loading = true;
  String? _loadError;

  ReaderThemePreset get _displayPreset {
    if (einkModeNotifier.value) return ReaderThemePreset.eink;
    if (oledActive()) return ReaderThemePreset.dark;
    return _preferences.themePreset;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _store.load();
    } catch (error) {
      _loadError = '$error';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _apply(Map<String, dynamic> changes, {bool tips = false}) {
    setState(() {
      _preferences = _preferences.copyWith(
        style: _preferences.style.update({
          ...changes,
          if (tips) 'tipsConfigured': true,
        }),
      );
      if (tips && changes['headerMode'] == 1) {
        _preferences = _preferences.copyWith(showSystemStatusBar: false);
      }
    });
    widget.onChanged(_preferences);
  }

  void _message(Object value) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$value')));
    }
  }

  @override
  Widget build(BuildContext context) => ReaderSettingsSheetFrame(
    preset: _displayPreset,
    title: '高级阅读样式',
    closeTooltip: '关闭高级阅读样式',
    scrollKey: const ValueKey('reader-advanced-style-scroll'),
    maxHeightFactor: .88,
    body: SizedBox(
      height: MediaQuery.sizeOf(context).height * .78,
      child: DefaultTabController(
        length: 4,
        child: Column(
          children: [
            const TabBar(
              isScrollable: true,
              tabs: [
                Tab(text: '页眉'),
                Tab(text: '页脚'),
                Tab(text: '整行下划线'),
                Tab(text: '高亮规则'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _tips(true),
                  _tips(false),
                  _underline(),
                  _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _loadError != null
                      ? _list([
                          Text('读取高亮规则失败：$_loadError'),
                          const SizedBox(height: 12),
                          const Text('现有规则文件已保留。修复文件或恢复备份后可重试。'),
                          OutlinedButton(
                            onPressed: _load,
                            child: const Text('重试'),
                          ),
                        ])
                      : ListenableBuilder(
                          listenable: _store,
                          builder: (_, _) => _rules(),
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _panelRows(List<Widget> children) => [
    for (final child in children)
      if (child is ListTile ||
          child is SwitchListTile ||
          child is ReaderPanelDropdown<int>)
        child
      else if (child is Divider)
        const ReaderSettingsDivider()
      else
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: child,
        ),
  ];

  Widget _list(List<Widget> children) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
    children: [ReaderPanelSections(children: _panelRows(children))],
  );

  Widget _tips(bool header) {
    final style = _preferences.style;
    final area = header ? 'header' : 'footer';
    final prefix = header ? 'tipHeader' : 'tipFooter';
    final enabled =
        style.integer('${area}Mode', header ? 2 : 0) == (header ? 1 : 0);
    return _list([
      SwitchListTile(
        title: const Text('自定义页眉页脚'),
        subtitle: const Text('关闭后使用原有的简洁 / 详细阅读信息'),
        value: readerHasConfiguredTips(style),
        onChanged: (on) => _apply({'tipsConfigured': on}),
      ),
      SwitchListTile(
        title: Text('显示${header ? '页眉' : '页脚'}信息'),
        value: enabled,
        onChanged: (on) => _apply({
          '${area}Mode': header ? (on ? 1 : 2) : (on ? 0 : 1),
        }, tips: true),
      ),
      if (header)
        SwitchListTile(
          title: const Text('页眉返回按钮'),
          value: style.flag('showHeaderBackButton'),
          onChanged: (on) => _apply({'showHeaderBackButton': on}, tips: true),
        ),
      for (final position in ['Left', 'Middle', 'Right'])
        _choice(
          {'Left': '左侧内容', 'Middle': '中间内容', 'Right': '右侧内容'}[position]!,
          style.integer(
            '$prefix$position',
            position == 'Left'
                ? (header ? 2 : 1)
                : position == 'Right'
                ? (header ? 3 : 6)
                : 0,
          ),
          readerTipLabels,
          (value) => _assignSlot('$prefix$position', value),
        ),
      const Divider(),
      for (final edge in ['Top', 'Bottom', 'Left', 'Right'])
        _slider(
          {'Top': '上边距', 'Bottom': '下边距', 'Left': '左边距', 'Right': '右边距'}[edge]!,
          style.number(
            '${area}Padding$edge',
            edge == 'Left' || edge == 'Right'
                ? 16
                : header
                ? 0
                : 6,
          ),
          0,
          100,
          1,
          (v) => _apply({'${area}Padding$edge': v.round()}, tips: true),
        ),
      SwitchListTile(
        title: const Text('显示分隔线'),
        value: style.flag(
          header ? 'showHeaderLine' : 'showFooterLine',
          !header,
        ),
        onChanged: (on) => _apply({
          header ? 'showHeaderLine' : 'showFooterLine': on,
        }, tips: true),
      ),
      _colorTile(
        '信息文字颜色（页眉页脚共用）',
        style.values['tipColor'],
        (value) => _apply({'tipColor': value ?? 0}, tips: true),
        fallbackLabel: '跟随正文',
        sentinelDefaults: true,
      ),
      _colorTile(
        '分隔线颜色（页眉页脚共用）',
        style.values['tipDividerColor'],
        (value) => _apply({'tipDividerColor': value ?? -1}, tips: true),
        fallbackLabel: '默认分隔线',
        sentinelDefaults: true,
      ),
      const Divider(),
      ListTile(
        title: Text('${header ? '页眉' : '页脚'}图片'),
        subtitle: Text(
          style.text('${area}Image').isEmpty
              ? '未选择'
              : style.text('${area}Image').split(RegExp(r'[/\\]')).last,
        ),
        trailing: Wrap(
          children: [
            IconButton(
              tooltip: '选择图片',
              icon: const Icon(Icons.image_outlined),
              onPressed: () => _pickTipImage(area),
            ),
            IconButton(
              tooltip: '移除图片',
              icon: const Icon(Icons.clear),
              onPressed: style.text('${area}Image').isEmpty
                  ? null
                  : () => _apply({
                      '${area}Image': '',
                      '${area}ImageEnabled': false,
                      '${area}ImageWidth': 0,
                      '${area}ImageHeight': 0,
                    }, tips: true),
            ),
          ],
        ),
      ),
      SwitchListTile(
        title: const Text('显示图片'),
        value: style.flag('${area}ImageEnabled'),
        onChanged: style.text('${area}Image').isEmpty
            ? null
            : (on) => _apply({'${area}ImageEnabled': on}, tips: true),
      ),
      for (final dimension in ['Width', 'Height'])
        ListTile(
          title: Text(dimension == 'Width' ? '图片原始宽度' : '图片原始高度'),
          subtitle: Text('${style.integer('${area}Image$dimension')} px'),
          onTap: () async {
            final value = await _numberDialog(
              context,
              '图片${dimension == 'Width' ? '宽度' : '高度'}',
              style.number('${area}Image$dimension'),
              min: 0,
              max: 32768,
            );
            if (value != null) {
              _apply({'${area}Image$dimension': value.round()}, tips: true);
            }
          },
        ),
    ]);
  }

  void _assignSlot(String key, int value) {
    const defaults = {
      'tipHeaderLeft': 2,
      'tipHeaderMiddle': 0,
      'tipHeaderRight': 3,
      'tipFooterLeft': 1,
      'tipFooterMiddle': 0,
      'tipFooterRight': 6,
    };
    final changes = <String, dynamic>{key: value};
    if (value != 0) {
      for (final entry in defaults.entries) {
        if (entry.key != key &&
            _preferences.style.integer(entry.key, entry.value) == value) {
          changes[entry.key] = 0;
        }
      }
    }
    _apply(changes, tips: true);
  }

  Future<void> _pickTipImage(String area) async {
    try {
      final image = await widget.onPickImage();
      if (image == null || !mounted) return;
      final codec = await ui.instantiateImageCodec(
        await File(image.path).readAsBytes(),
      );
      final frame = await codec.getNextFrame();
      final width = frame.image.width;
      final height = frame.image.height;
      frame.image.dispose();
      codec.dispose();
      if (mounted) {
        _apply({
          '${area}Image': image.path,
          '${area}ImageEnabled': true,
          '${area}ImageWidth': width,
          '${area}ImageHeight': height,
        }, tips: true);
      }
    } catch (error) {
      _message('无法读取图片：$error');
    }
  }

  Widget _underline() {
    final style = _preferences.style;
    return _list([
      SwitchListTile(
        title: const Text('启用整行下划线'),
        value: style.flag('underline'),
        onChanged: (value) => _apply({'underline': value}),
      ),
      _choice(
        '线条样式',
        style.flag('dottedLine') ? 1 : 0,
        const {0: '实线', 1: '虚线'},
        (value) => _apply({'dottedLine': value == 1}),
      ),
      _colorTile(
        '日间颜色',
        style.values['underlineColor'] ?? '#3E3D3B',
        (value) => _apply({'underlineColor': value ?? '#3E3D3B'}),
      ),
      _colorTile(
        '夜间颜色',
        style.values['underlineColorNight'] ?? '#ADADAD',
        (value) => _apply({'underlineColorNight': value ?? '#ADADAD'}),
      ),
      _slider(
        '线宽',
        style.number('underlineHeight', 1),
        1,
        20,
        1,
        (value) => _apply({'underlineHeight': value.round()}),
      ),
      _slider(
        '下移距离',
        style.number('underlinePadding', 10),
        0,
        20,
        1,
        (value) => _apply({'underlinePadding': value.round()}),
      ),
      SwitchListTile(
        title: const Text('延伸至整行宽度'),
        value: style.flag('underlineExtend'),
        onChanged: (value) => _apply({'underlineExtend': value}),
      ),
      if (style.flag('dottedLine')) ...[
        _slider(
          '虚线长度',
          style.number('dottedBase', 6),
          1,
          20,
          1,
          (value) => _apply({'dottedBase': value}),
        ),
        _slider(
          '虚线间距',
          style.number('dottedRatio', 6),
          1,
          20,
          1,
          (value) => _apply({'dottedRatio': value}),
        ),
      ],
    ]);
  }

  Widget _rules() {
    final links = _preferences.style.strings('linkedHighlightRuleIds').toSet();
    final linkedOnly = _preferences.style.flag('useLinkedHighlightRules');
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: _store.rules.length + 1,
      itemBuilder: (context, index) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: index == 0
            ? ReaderPanelSections(
                children: _panelRows([
                  SwitchListTile(
                    title: const Text('只使用当前预设关联的规则'),
                    subtitle: const Text('关闭时使用全部已启用规则；规则内容在各预设间共用'),
                    value: linkedOnly,
                    onChanged: (value) =>
                        _apply({'useLinkedHighlightRules': value}),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _editRule(),
                        icon: const Icon(Icons.add),
                        label: const Text('新建规则'),
                      ),
                      OutlinedButton(
                        onPressed: _importRules,
                        child: const Text('粘贴导入'),
                      ),
                      OutlinedButton(
                        onPressed: _importFile,
                        child: const Text('文件导入'),
                      ),
                      OutlinedButton(
                        onPressed: _exportRules,
                        child: const Text('导出规则'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_store.assetErrors.isNotEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('部分规则资源加载失败'),
                            const Text(
                              '字体使用阅读字体，背景图片暂不绘制，SVG暂用实线。重新选择有效资源后保存，或重试加载。',
                            ),
                            for (final error in _store.assetErrors.values)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: SelectableText(error),
                              ),
                            TextButton(
                              onPressed: () async {
                                try {
                                  await _store.retryAssets();
                                } catch (error) {
                                  _message(error);
                                }
                              },
                              child: const Text('重试资源'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_store.rules.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('暂无规则。创建匹配文字的正则，为命中的文字设置颜色、字体、背景图片和下划线。'),
                    ),
                ]),
              )
            : _ruleCard(index - 1, links),
      ),
    );
  }

  Widget _ruleCard(int i, Set<String> links) => ReaderPanelCard(
    preset: _displayPreset,
    child: Column(
      children: [
        ListTile(
          title: Text(
            _store.rules[i].name.isEmpty ? '未命名规则' : _store.rules[i].name,
          ),
          subtitle: Text(
            _store.rules[i].pattern,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _editRule(_store.rules[i]),
          trailing: Switch(
            value: _store.rules[i].enabled,
            onChanged: (value) =>
                _saveRule(_store.rules[i].copyWith({'enabled': value})),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: CheckboxListTile(
                dense: true,
                title: const Text('关联当前预设'),
                value: links.contains(_store.rules[i].id),
                onChanged: (value) {
                  final next = {...links};
                  if (value == true) {
                    next.add(_store.rules[i].id);
                  } else {
                    next.remove(_store.rules[i].id);
                  }
                  _apply({'linkedHighlightRuleIds': next.toList()});
                },
              ),
            ),
            IconButton(
              tooltip: '上移',
              onPressed: i == 0
                  ? null
                  : () => _store.move(_store.rules[i].id, -1),
              icon: const Icon(Icons.arrow_upward),
            ),
            IconButton(
              tooltip: '下移',
              onPressed: i == _store.rules.length - 1
                  ? null
                  : () => _store.move(_store.rules[i].id, 1),
              icon: const Icon(Icons.arrow_downward),
            ),
            IconButton(
              tooltip: '删除',
              onPressed: () => _deleteRule(_store.rules[i]),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ],
    ),
  );

  Future<void> _saveRule(ReaderHighlightRule rule) async {
    try {
      await _store.upsert(rule);
    } catch (error) {
      _message(error);
    }
  }

  Future<void> _editRule([ReaderHighlightRule? rule]) async {
    final preset = _displayPreset;
    final panelStyle = ReaderPanelStyle.of(context, preset);
    final panelTheme = panelStyle.theme(Theme.of(context));
    final saved = await showModalBottomSheet<ReaderHighlightRule>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: panelStyle.background,
      builder: (_) => RawSystemInsets(
        child: ReaderSettingsTheme(
          preset: preset,
          child: Theme(
            data: panelTheme,
            child: Material(
              color: panelStyle.background,
              child: _RuleEditor(
                rule:
                    rule ??
                    ReaderHighlightRule({
                      'id': ReaderHighlightRuleStore.newId(),
                    }),
                onPickImage: widget.onPickImage,
                onPickFont: widget.onPickFont,
              ),
            ),
          ),
        ),
      ),
    );
    if (saved != null) await _saveRule(saved);
  }

  Future<void> _deleteRule(ReaderHighlightRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除高亮规则'),
        content: Text('删除“${rule.name.isEmpty ? rule.pattern : rule.name}”？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        await _store.delete(rule.id);
        final links = _preferences.style.strings('linkedHighlightRuleIds')
          ..remove(rule.id);
        if (mounted) _apply({'linkedHighlightRuleIds': links});
      } catch (error) {
        _message(error);
      }
    }
  }

  Future<void> _importRules() async {
    final source = await _textDialog(
      context,
      '导入高亮规则 JSON',
      '',
      multiline: true,
    );
    if (source == null) return;
    try {
      final count = await _store.importJson(source);
      _message('已导入 $count 条规则');
    } catch (error) {
      _message('导入失败：$error');
    }
  }

  Future<void> _importFile() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'JSON',
            extensions: ['json'],
            uniformTypeIdentifiers: ['public.json'],
          ),
        ],
      );
      if (file == null) return;
      if (await file.length() > 4 * 1024 * 1024) {
        throw const FormatException('规则文件不能超过4MB');
      }
      final count = await _store.importJson(await file.readAsString());
      _message('已导入 $count 条规则');
    } catch (error) {
      _message('文件导入失败，可使用粘贴导入：$error');
    }
  }

  Future<void> _exportRules() async {
    final source = _store.exportJson();
    await Clipboard.setData(ClipboardData(text: source));
    if (!mounted) return;
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('规则已复制'),
        content: Text('已复制 ${_store.rules.length} 条规则的JSON，可粘贴到其他设备导入。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('完成'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('另存为文件'),
          ),
        ],
      ),
    );
    if (save != true) return;
    try {
      final saved =
          await const AppMethodChannel(
            'fqapp/library_backup',
          ).invokeMethod<bool>('saveBackup', {
            'name': 'highlightRule.json',
            'bytes': Uint8List.fromList(utf8.encode(source)),
          }) ??
          false;
      if (!saved) return;
      _message('规则已导出');
    } catch (error) {
      _message('此平台无法另存文件，JSON已保留在剪贴板：$error');
    }
  }

  Widget _colorTile(
    String label,
    Object? color,
    ValueChanged<int?> onChanged, {
    String fallbackLabel = '跟随正文',
    bool sentinelDefaults = false,
  }) => _readerColorTile(
    context,
    label,
    color,
    onChanged,
    fallbackLabel: fallbackLabel,
    sentinelDefaults: sentinelDefaults,
  );
}

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    required this.rule,
    required this.onPickImage,
    required this.onPickFont,
  });
  final ReaderHighlightRule rule;
  final Future<ReaderBackgroundImage?> Function() onPickImage;
  final Future<ReaderFont?> Function() onPickFont;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  late ReaderHighlightRule _rule = widget.rule;
  bool _night = false;
  String? _error;
  void _change(Map<String, dynamic> changes) => setState(() {
    _rule = _rule.copyWith(changes);
    _error = null;
  });

  void _setNightFollowDay(bool follow) {
    final changes = <String, dynamic>{'nightFollowDay': follow};
    if (!follow) {
      for (final key in ['textColor', 'bgColor', 'underlineColor']) {
        if (_rule.nightColorMode(key) == 2) continue;
        final color =
            _rule.config.values['${key}Night'] ?? _rule.config.values[key];
        changes['${key}Night'] = color;
        changes['${key}NightMode'] = color == null ? 2 : 1;
      }
    }
    _change(changes);
  }

  void _setNightColorMode(String key, int mode) => _change({
    '${key}NightMode': mode,
    if (mode == 1)
      '${key}Night':
          _rule.config.values['${key}Night'] ??
          _rule.config.values[key] ??
          const Color(0xFF333333).toARGB32(),
  });

  @override
  Widget build(BuildContext context) {
    final config = _rule.config;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .92,
      child: Column(
        children: [
          Row(
            children: [
              const SizedBox(width: 16),
              const Expanded(
                child: Text(
                  '编辑高亮规则',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(onPressed: _save, child: const Text('保存')),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                MediaQuery.viewInsetsOf(context).bottom + 32,
              ),
              children: [
                _textField('规则名称', 'name'),
                _textField('匹配正则表达式', 'pattern', multiline: true),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                SwitchListTile(
                  title: const Text('启用规则'),
                  value: _rule.enabled,
                  onChanged: (value) => _change({'enabled': value}),
                ),
                SwitchListTile(
                  title: const Text('跨段落匹配'),
                  value: config.flag('matchAcrossParagraphs'),
                  onChanged: (value) =>
                      _change({'matchAcrossParagraphs': value}),
                ),
                _choice(
                  '作用范围',
                  config.integer('targetScope'),
                  const {0: '标题和正文', 1: '仅标题', 2: '仅正文'},
                  (value) => _change({'targetScope': value}),
                ),
                _textField('测试文字', 'sampleText', multiline: true),
                if (config.text('sampleText').isNotEmpty) _sample(),
                const Divider(),
                _choice('编辑配色', _night ? 1 : 0, const {
                  0: '日间',
                  1: '夜间',
                }, (value) => setState(() => _night = value == 1)),
                if (_night)
                  SwitchListTile(
                    title: const Text('夜间跟随日间配色'),
                    value: _rule.followsDayAtNight,
                    onChanged: _setNightFollowDay,
                  ),
                for (final key in [
                  'textColor',
                  'bgColor',
                  'underlineColor',
                ]) ...[
                  if (_night && !_rule.followsDayAtNight)
                    _choice(
                      '${_colorName(key)}模式',
                      _rule.nightColorMode(key),
                      const {0: '跟随日间', 1: '自定义', 2: '不设置'},
                      (value) => _setNightColorMode(key, value),
                    ),
                  if (!_night ||
                      (!_rule.followsDayAtNight &&
                          _rule.nightColorMode(key) == 1))
                    _readerColorTile(
                      context,
                      _colorName(key),
                      config.values[_night ? '${key}Night' : key],
                      (value) => _change({
                        _night ? '${key}Night' : key: value,
                        if (_night) '${key}NightMode': value == null ? 2 : 1,
                      }),
                      fallbackLabel: key == 'bgColor' ? '不设置' : '跟随正文',
                      resetLabel: _night ? '不设置' : '恢复默认',
                      swatchKey: ValueKey(
                        'highlight-rule-color-swatch-${_night ? 'night' : 'day'}-$key',
                      ),
                      pickerTitle:
                          '${_night ? '夜间' : '日间'} · ${_colorName(key)}',
                      defaultPickerColor: _defaultRuleColor(key, _night),
                      swatches: _ruleColorSwatches(key, _night),
                      previewBuilder: (context, color) =>
                          _buildColorPreview(context, key, color),
                    ),
                ],
                const Divider(),
                _choice(
                  '下划线样式',
                  config.integer('underlineMode'),
                  const {
                    0: '无',
                    1: '实线',
                    2: '虚线',
                    3: '波浪线',
                    4: '双线',
                    5: 'SVG路径',
                  },
                  (value) => _change({'underlineMode': value}),
                ),
                _slider(
                  '下划线宽度',
                  config.number('underlineWidth', 1),
                  .1,
                  10,
                  .1,
                  (value) => _change({'underlineWidth': value}),
                ),
                _slider(
                  '下划线偏移',
                  config.number('underlineOffset', 2),
                  0,
                  20,
                  .1,
                  (value) => _change({'underlineOffset': value}),
                ),
                if (config.integer('underlineMode') == 5)
                  _textField(
                    'SVG path（100单位宽，y=50为基线）',
                    'underlineSvgPath',
                    multiline: true,
                  ),
                const Divider(),
                ListTile(
                  title: const Text('匹配区域背景图片'),
                  subtitle: Text(
                    config.text('bgImage').isEmpty
                        ? '未选择'
                        : config.text('bgImage').split(RegExp(r'[/\\]')).last,
                  ),
                  trailing: Wrap(
                    children: [
                      IconButton(
                        tooltip: '选择背景图片',
                        onPressed: () async {
                          try {
                            final image = await widget.onPickImage();
                            if (image != null && mounted) {
                              _change({'bgImage': image.path});
                            }
                          } catch (error) {
                            _showError(error);
                          }
                        },
                        icon: const Icon(Icons.image_outlined),
                      ),
                      IconButton(
                        tooltip: '清除背景图片',
                        onPressed: () => _change({'bgImage': null}),
                        icon: const Icon(Icons.clear),
                      ),
                    ],
                  ),
                ),
                _choice(
                  '背景图片填充',
                  config.integer('bgImageFit'),
                  const {0: '平铺', 1: '拉伸', 2: '覆盖', 3: '九切片'},
                  (value) => _change({'bgImageFit': value}),
                ),
                _slider(
                  '背景图片缩放',
                  config.number('bgImageScale', 1),
                  .1,
                  5,
                  .1,
                  (value) => _change({'bgImageScale': value}),
                ),
                if (config.integer('bgImageFit') == 3)
                  for (final key in ['npLeft', 'npRight', 'npTop', 'npBottom'])
                    _slider(
                      {
                        'npLeft': '九切片左边界',
                        'npRight': '九切片右边界',
                        'npTop': '九切片上边界',
                        'npBottom': '九切片下边界',
                      }[key]!,
                      config.number(key, .1),
                      0,
                      .5,
                      .01,
                      (value) => _change({key: value}),
                    ),
                const Divider(),
                ListTile(
                  title: const Text('规则字体'),
                  subtitle: Text(
                    config.text('fontPath').isEmpty
                        ? '跟随阅读字体'
                        : config.text('fontPath').split(RegExp(r'[/\\]')).last,
                  ),
                  trailing: Wrap(
                    children: [
                      IconButton(
                        tooltip: '选择字体',
                        onPressed: () async {
                          try {
                            final font = await widget.onPickFont();
                            if (font != null && mounted) {
                              _change({'fontPath': font.path});
                            }
                          } catch (error) {
                            _showError(error);
                          }
                        },
                        icon: const Icon(Icons.font_download_outlined),
                      ),
                      IconButton(
                        tooltip: '恢复阅读字体',
                        onPressed: () => _change({'fontPath': null}),
                        icon: const Icon(Icons.clear),
                      ),
                    ],
                  ),
                ),
                _slider(
                  '字重',
                  config.number('fontWeight', 400),
                  100,
                  900,
                  100,
                  (value) => _change({'fontWeight': value.round()}),
                ),
                SwitchListTile(
                  title: const Text('斜体'),
                  value: config.flag('isItalic'),
                  onChanged: (value) => _change({'isItalic': value}),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _colorName(String key) =>
      {'textColor': '文字颜色', 'bgColor': '背景颜色', 'underlineColor': '下划线颜色'}[key]!;

  Color _defaultRuleColor(String key, bool night) {
    if (key == 'bgColor') {
      return night ? const Color(0x55F9A825) : const Color(0x55FFF176);
    }
    return night ? const Color(0xFFFFD54F) : const Color(0xFFC62828);
  }

  List<Color> _ruleColorSwatches(String key, bool night) {
    if (key == 'bgColor') {
      return night
          ? _kHighlightNightBackgroundSwatches
          : _kHighlightDayBackgroundSwatches;
    }
    return night
        ? _kHighlightNightForegroundSwatches
        : _kHighlightDayForegroundSwatches;
  }

  Widget _buildColorPreview(BuildContext context, String key, Color color) {
    final scheme = Theme.of(context).colorScheme;
    final paperBg = _night
        ? ReaderThemePreset.dark.backgroundColor
        : ReaderThemePreset.light.backgroundColor;
    final paperFg = _night
        ? ReaderThemePreset.dark.textColor
        : ReaderThemePreset.light.textColor;
    final textColor = key == 'textColor'
        ? color
        : (_rule.color('textColor', _night) == null
              ? paperFg
              : Color(_rule.color('textColor', _night)!));
    final bgColor = key == 'bgColor'
        ? color
        : (_rule.color('bgColor', _night) == null
              ? null
              : Color(_rule.color('bgColor', _night)!));
    final underlineColor = key == 'underlineColor'
        ? color
        : (_rule.color('underlineColor', _night) == null
              ? null
              : Color(_rule.color('underlineColor', _night)!));
    final showUnderline =
        key == 'underlineColor' || _rule.config.integer('underlineMode') != 0;
    final rawSample = _rule.config.text('sampleText').trim();
    final highlightSnippet = rawSample.isEmpty
        ? '高亮规则预览效果'
        : (rawSample.runes.length > 16
              ? String.fromCharCodes(rawSample.runes.take(16))
              : rawSample);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: paperBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _night ? '夜间效果预览' : '日间效果预览',
            style: TextStyle(
              color: paperFg.withValues(alpha: 0.65),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              style: TextStyle(color: paperFg, fontSize: 15, height: 1.5),
              children: [
                const TextSpan(text: '正文中的'),
                TextSpan(
                  text: highlightSnippet,
                  style: TextStyle(
                    color: textColor,
                    backgroundColor: bgColor,
                    decoration: showUnderline ? TextDecoration.underline : null,
                    decorationColor: underlineColor ?? textColor,
                    decorationThickness: 2,
                  ),
                ),
                const TextSpan(text: '将按此配色显示。'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _textField(String label, String key, {bool multiline = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: TextFormField(
          key: ValueKey(key),
          initialValue: _rule.config.text(key),
          minLines: multiline ? 2 : 1,
          maxLines: multiline ? 5 : 1,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
          onChanged: (value) => _change({key: value}),
        ),
      );

  Widget _sample() {
    final source = _rule.config.text('sampleText');
    final error = _rule.validationError;
    if (error != null) {
      return Text(
        error,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final matches = _rule.expression
        .allMatches(source)
        .where((match) => match.end > match.start)
        .toList();
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: source.substring(cursor, match.start)));
      }
      spans.add(
        TextSpan(
          text: source.substring(match.start, match.end),
          style: TextStyle(
            color: _rule.color('textColor', _night) == null
                ? null
                : Color(_rule.color('textColor', _night)!),
            backgroundColor: _rule.color('bgColor', _night) == null
                ? null
                : Color(_rule.color('bgColor', _night)!),
            fontWeight:
                FontWeight.values[(_rule.config.integer('fontWeight', 400) ~/
                            100 -
                        1)
                    .clamp(0, 8)],
            fontStyle: _rule.config.flag('isItalic')
                ? FontStyle.italic
                : FontStyle.normal,
            decoration: _rule.config.integer('underlineMode') == 0
                ? null
                : TextDecoration.underline,
            decorationColor: _rule.color('underlineColor', _night) == null
                ? null
                : Color(_rule.color('underlineColor', _night)!),
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < source.length) {
      spans.add(TextSpan(text: source.substring(cursor)));
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('匹配 ${matches.length} 处'),
            const SizedBox(height: 8),
            Text.rich(TextSpan(children: spans)),
          ],
        ),
      ),
    );
  }

  void _showError(Object error) {
    if (mounted) setState(() => _error = '$error');
  }

  void _save() {
    final error = _rule.validationError;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, _rule.normalized());
  }
}

Widget _choice(
  String label,
  int value,
  Map<int, String> options,
  ValueChanged<int> onChanged,
) => ReaderPanelDropdown<int>(
  label: label,
  value: options.containsKey(value) ? value : options.keys.first,
  items: options.entries
      .map(
        (entry) => DropdownMenuItem(value: entry.key, child: Text(entry.value)),
      )
      .toList(),
  onChanged: (value) {
    if (value != null) onChanged(value);
  },
);

Widget _slider(
  String label,
  double value,
  double min,
  double max,
  double step,
  ValueChanged<double> onChanged,
) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Row(
      children: [
        Expanded(child: Text(label)),
        Text(value.toStringAsFixed(step < 1 ? (step < .1 ? 2 : 1) : 0)),
      ],
    ),
    Slider(
      value: value.clamp(min, max),
      min: min,
      max: max,
      divisions: ((max - min) / step).round(),
      onChanged: (value) => onChanged((value / step).round() * step),
    ),
  ],
);

const List<Color> _kHighlightDayForegroundSwatches = [
  Color(0xFFC62828),
  Color(0xFFD84315),
  Color(0xFFB26A00),
  Color(0xFF2E7D32),
  Color(0xFF00695C),
  Color(0xFF1565C0),
  Color(0xFF3949AB),
  Color(0xFF6A1B9A),
  Color(0xFFAD1457),
  Color(0xFF292724),
  Color(0xFF455A64),
  Color(0xFF5D4037),
];

const List<Color> _kHighlightNightForegroundSwatches = [
  Color(0xFFFF8A80),
  Color(0xFFFFAB91),
  Color(0xFFFFD54F),
  Color(0xFFAED581),
  Color(0xFF80CBC4),
  Color(0xFF81D4FA),
  Color(0xFF9FA8DA),
  Color(0xFFCE93D8),
  Color(0xFFF48FB1),
  Color(0xFFE0E0E0),
  Color(0xFFFFF3E0),
  Color(0xFF80DEEA),
];

const List<Color> _kHighlightDayBackgroundSwatches = [
  Color(0x55FFF176),
  Color(0x55FFCC80),
  Color(0x55FFAB91),
  Color(0x55F48FB1),
  Color(0x55CE93D8),
  Color(0x5590CAF9),
  Color(0x5580DEEA),
  Color(0x55A5D6A7),
  Color(0x40BDBDBD),
  Color(0xFFFFF9C4),
  Color(0xFFE1F5FE),
  Color(0xFFE8F5E9),
];

const List<Color> _kHighlightNightBackgroundSwatches = [
  Color(0x55B71C1C),
  Color(0x55E65100),
  Color(0x55F9A825),
  Color(0x552E7D32),
  Color(0x5500695C),
  Color(0x551565C0),
  Color(0x554527A0),
  Color(0x55880E4F),
  Color(0x55616161),
  Color(0x40FFE082),
  Color(0x4080DEEA),
  Color(0x40CE93D8),
];

Widget _readerColorTile(
  BuildContext context,
  String label,
  Object? raw,
  ValueChanged<int?> onChanged, {
  String fallbackLabel = '跟随正文',
  bool sentinelDefaults = false,
  Key? swatchKey,
  String? pickerTitle,
  Color? defaultPickerColor,
  List<Color>? swatches,
  Widget Function(BuildContext context, Color color)? previewBuilder,
  String resetLabel = '恢复默认',
}) => _ReaderColorTile(
  label: label,
  raw: raw,
  onChanged: onChanged,
  fallbackLabel: fallbackLabel,
  sentinelDefaults: sentinelDefaults,
  swatchKey: swatchKey,
  pickerTitle: pickerTitle,
  defaultPickerColor: defaultPickerColor,
  swatches: swatches,
  previewBuilder: previewBuilder,
  resetLabel: resetLabel,
);

class _ReaderColorTile extends StatefulWidget {
  const _ReaderColorTile({
    required this.label,
    required this.raw,
    required this.onChanged,
    required this.fallbackLabel,
    required this.sentinelDefaults,
    required this.resetLabel,
    this.swatchKey,
    this.pickerTitle,
    this.defaultPickerColor,
    this.swatches,
    this.previewBuilder,
  });

  final String label;
  final Object? raw;
  final ValueChanged<int?> onChanged;
  final String fallbackLabel;
  final bool sentinelDefaults;
  final Key? swatchKey;
  final String? pickerTitle;
  final Color? defaultPickerColor;
  final List<Color>? swatches;
  final Widget Function(BuildContext context, Color color)? previewBuilder;
  final String resetLabel;

  @override
  State<_ReaderColorTile> createState() => _ReaderColorTileState();
}

class _ReaderColorTileState extends State<_ReaderColorTile> {
  bool _picking = false;

  Future<void> _openPicker(Color initialColor) async {
    if (_picking) return;
    _picking = true;
    try {
      final result = await showReaderColorPickerSheet(
        context,
        title: widget.pickerTitle ?? widget.label,
        initialColor: initialColor,
        allowAlpha: !widget.sentinelDefaults,
        swatches: widget.swatches,
        previewBuilder: widget.previewBuilder,
        allowReset: true,
        resetLabel: widget.resetLabel,
      );
      if (!mounted || result == null) return;
      if (result.resetToDefault) {
        widget.onChanged(null);
      } else if (result.color != null) {
        widget.onChanged(result.color!.toARGB32());
      }
    } finally {
      _picking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final inherited =
        widget.raw == null ||
        (widget.sentinelDefaults && (widget.raw == 0 || widget.raw == -1));
    final fallback =
        widget.defaultPickerColor ?? Theme.of(context).colorScheme.onSurface;
    final color = inherited ? fallback : readerRuleColor(widget.raw, fallback);

    return ListTile(
      contentPadding: ReaderPanelStyle.rowPadding,
      title: Text(widget.label),
      subtitle: Text(
        inherited ? widget.fallbackLabel : formatReaderHexColor(color),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: '点击选择颜色',
            child: Padding(
              key: widget.swatchKey,
              padding: const EdgeInsets.all(4),
              child: ReaderColorSwatch(
                color: color,
                size: 28,
                circle: true,
                borderColor: Theme.of(context).dividerColor,
                unset: inherited,
              ),
            ),
          ),
          IconButton(
            tooltip: widget.resetLabel,
            onPressed: () => widget.onChanged(null),
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      onTap: () => _openPicker(color),
    );
  }
}

Future<String?> _textDialog(
  BuildContext context,
  String title,
  String value, {
  bool multiline = false,
  String? Function(String)? validator,
}) async {
  final controller = TextEditingController(text: value);
  String? error;
  try {
    return await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 480,
            child: TextField(
              controller: controller,
              autofocus: true,
              minLines: multiline ? 6 : 1,
              maxLines: multiline ? 12 : 1,
              decoration: InputDecoration(errorText: error),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                error = validator?.call(controller.text);
                if (error == null) {
                  Navigator.pop(context, controller.text);
                } else {
                  setState(() {});
                }
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  } finally {
    controller.dispose();
  }
}

Future<double?> _numberDialog(
  BuildContext context,
  String title,
  double value, {
  required double min,
  required double max,
}) async {
  final source = await _textDialog(
    context,
    title,
    value.round().toString(),
    validator: (source) {
      final number = double.tryParse(source);
      return number == null || !number.isFinite || number < min || number > max
          ? '请输入 $min 至 $max 之间的数值'
          : null;
    },
  );
  return source == null ? null : double.parse(source);
}
