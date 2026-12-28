import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/txt_toc_rule.dart';
import '../../services/imported_book_store.dart';
import '../../services/reader_preferences.dart';
import '../../services/txt_toc_rule_store.dart';
import '../../services/txt_toc_splitter.dart';
import '../system_insets_scope.dart';
import 'settings/reader_settings_widgets.dart';

/// Bottom sheet allowing the reader to preview and apply any built-in or custom
/// TXT TOC rule to re-split a locally imported TXT book in-place.
Future<({TxtTocRule? rule, String? customPattern})?> showTxtTocResplitSheet({
  required BuildContext context,
  required String bookId,
  required ReaderThemePreset preset,
  ImportedBookStore? bookStore,
}) => showModalBottomSheet<({TxtTocRule? rule, String? customPattern})>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (_) => RawSystemInsets(
    child: _TxtTocResplitSheet(
      bookId: bookId,
      preset: preset,
      bookStore: bookStore ?? ImportedBookStore.instance,
    ),
  ),
);

class _TxtTocResplitSheet extends StatefulWidget {
  const _TxtTocResplitSheet({
    required this.bookId,
    required this.preset,
    required this.bookStore,
  });

  final String bookId;
  final ReaderThemePreset preset;
  final ImportedBookStore bookStore;

  @override
  State<_TxtTocResplitSheet> createState() => _TxtTocResplitSheetState();
}

class _TxtTocResplitSheetState extends State<_TxtTocResplitSheet> {
  String? _sourceText;
  String? _selectedRuleId;
  final _customPattern = TextEditingController();
  bool _useCustom = false;
  bool _loadingSource = true;
  bool _previewing = false;
  TxtSplitOutcome? _preview;
  String? _error;
  int _previewGeneration = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _customPattern.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      await TxtTocRuleStore.instance.load();
      final book = await widget.bookStore.book(widget.bookId);
      final source = await widget.bookStore.readTxtSource(widget.bookId);
      if (!mounted) return;
      setState(() {
        _sourceText = source;
        _selectedRuleId = book?.tocRuleId ?? TxtTocRule.autoRuleId;
        if (book?.tocRuleId == 'custom' && book?.tocRulePattern != null) {
          _useCustom = true;
          _customPattern.text = book!.tocRulePattern!;
        }
        _loadingSource = false;
      });
      await _runPreview();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingSource = false;
        _error = error is FormatException ? error.message : '无法读取本地 TXT 原文';
      });
    }
  }

  TxtTocRule? get _selectedRule =>
      _useCustom ? null : TxtTocRuleStore.instance.ruleById(_selectedRuleId);

  Future<void> _runPreview() async {
    final source = _sourceText;
    if (source == null) return;
    final gen = ++_previewGeneration;
    setState(() {
      _previewing = true;
      _error = null;
    });
    try {
      final outcome = await TxtTocSplitter.splitInIsolate(
        source,
        explicitRule: _selectedRule,
        customPattern: _useCustom ? _customPattern.text.trim() : null,
        enabledRules: TxtTocRuleStore.instance.enabledRules,
      );
      if (!mounted || gen != _previewGeneration) return;
      setState(() {
        _preview = outcome;
        _previewing = false;
      });
    } catch (error) {
      if (!mounted || gen != _previewGeneration) return;
      setState(() {
        _preview = null;
        _previewing = false;
        _error = error is FormatException ? error.message : '预览失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final rules = TxtTocRuleStore.instance.rules;
    final preview = _preview;
    return ReaderSettingsSheetFrame(
      preset: widget.preset,
      title: 'TXT 目录规则与重切',
      closeTooltip: '关闭目录规则',
      scrollKey: const ValueKey('txt-toc-resplit-scroll'),
      children: [
        if (_loadingSource)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              '切换规则可实时预览分章效果；应用重切会自动迁移当前阅读进度、书签与划线，并清理旧正文手动编辑。',
              style: TextStyle(fontSize: 12),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const ValueKey('txt-resplit-rule-auto'),
                label: const Text('智能自动'),
                selected:
                    !_useCustom && _selectedRuleId == TxtTocRule.autoRuleId,
                onSelected: (_) {
                  setState(() {
                    _useCustom = false;
                    _selectedRuleId = TxtTocRule.autoRuleId;
                  });
                  unawaited(_runPreview());
                },
              ),
              for (final rule in rules)
                ChoiceChip(
                  key: ValueKey('txt-resplit-rule-${rule.id}'),
                  label: Text(rule.name),
                  selected: !_useCustom && _selectedRuleId == rule.id,
                  onSelected: (_) {
                    setState(() {
                      _useCustom = false;
                      _selectedRuleId = rule.id;
                    });
                    unawaited(_runPreview());
                  },
                ),
              ChoiceChip(
                key: const ValueKey('txt-resplit-rule-custom'),
                label: const Text('临时自定义正则'),
                selected: _useCustom,
                onSelected: (_) {
                  setState(() => _useCustom = true);
                  if (_customPattern.text.trim().isNotEmpty) {
                    unawaited(_runPreview());
                  }
                },
              ),
            ],
          ),
          if (_useCustom) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('txt-resplit-custom-input'),
                    controller: _customPattern,
                    decoration: const InputDecoration(
                      labelText: '章节标题正则',
                      hintText: r'例如：^===.*===$',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  key: const ValueKey('txt-resplit-preview-btn'),
                  onPressed: _previewing ? null : _runPreview,
                  child: const Text('预览'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          if (_previewing)
            const LinearProgressIndicator()
          else if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (preview != null) ...[
            Text(
              '预览结果：共 ${preview.chapters.length} 章'
              '${preview.ruleName != null ? '（${preview.ruleName}）' : ''}',
              key: const ValueKey('txt-resplit-preview-summary'),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 6),
            for (final sample in preview.chapters.take(6))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '• ${sample.volumeName.isNotEmpty ? '[${sample.volumeName}] ' : ''}${sample.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            if (preview.chapters.length > 6)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '… 共 ${preview.chapters.length} 章，末章：${preview.chapters.last.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('txt-resplit-apply'),
            onPressed: _previewing || preview == null
                ? null
                : () => Navigator.pop(context, (
                    rule: _selectedRule,
                    customPattern: _useCustom
                        ? _customPattern.text.trim()
                        : null,
                  )),
            child: const Text('应用并重切目录'),
          ),
        ],
      ],
    );
  }
}
