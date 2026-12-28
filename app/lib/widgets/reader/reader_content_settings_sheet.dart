import 'package:flutter/material.dart';

import '../../services/reader_config_values.dart';
import '../../services/reader_content_config.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_style_store.dart';
import 'reader_menu_settings_sheet.dart';
import 'settings/reader_settings_widgets.dart';

Future<void> showReaderContentSettingsSheet({
  required BuildContext context,
  required ReaderThemePreset preset,
  required String bookId,
  required VoidCallback onChanged,
  required VoidCallback onReplacement,
  VoidCallback? onEpubLayoutChanged,
  bool epub = false,
}) async {
  final layout = epub
      ? await ReaderEpubLayoutPreferences.load(bookId)
      : const ReaderConfigValues();
  if (!context.mounted) return;
  await showReaderMenuSheet(
    context: context,
    preset: preset,
    title: '内容设置',
    builder: (_) => _ReaderContentEditor(
      bookId: bookId,
      onChanged: onChanged,
      onReplacement: onReplacement,
      onEpubLayoutChanged: onEpubLayoutChanged,
      epub: epub,
      layout: layout,
    ),
  );
}

class _ReaderContentEditor extends StatefulWidget {
  const _ReaderContentEditor({
    required this.bookId,
    required this.onChanged,
    required this.onReplacement,
    this.onEpubLayoutChanged,
    required this.epub,
    required this.layout,
  });
  final String bookId;
  final VoidCallback onChanged, onReplacement;
  final VoidCallback? onEpubLayoutChanged;
  final bool epub;
  final ReaderConfigValues layout;
  @override
  State<_ReaderContentEditor> createState() => _ReaderContentEditorState();
}

class _ReaderContentEditorState extends State<_ReaderContentEditor> {
  final store = ReaderStyleStore.instance;
  late ReaderConfigValues layout = widget.layout;
  String? error;
  Future<void> change(
    Future<void> Function() action, {
    bool epubLayout = false,
  }) async {
    try {
      await action();
      if (epubLayout) {
        (widget.onEpubLayoutChanged ?? widget.onChanged)();
      } else {
        widget.onChanged();
      }
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> color(String key) async {
    final controller = TextEditingController(
      text: ReaderContentConfig.global
          .integer(key, 0xff888888)
          .toRadixString(16),
    );
    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('ARGB颜色'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'ff888888'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              int.tryParse(controller.text.replaceFirst('#', ''), radix: 16),
            ),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      await change(() => ReaderContentConfig.saveGlobal({key: result}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = store.book(widget.bookId);
    final global = ReaderContentConfig.global;
    return ReaderPanelSections(
      children: [
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const ReaderSettingsSectionHeader(title: '所有书籍'),
        ReaderPanelDropdown<int>(
          label: '简繁转换',
          value: global.integer('chineseConverterType'),
          items: const [
            DropdownMenuItem(value: 0, child: Text('不转换')),
            DropdownMenuItem(value: 1, child: Text('繁体转简体')),
            DropdownMenuItem(value: 2, child: Text('简体转繁体')),
          ],
          onChanged: (v) => change(
            () => ReaderContentConfig.saveGlobal({'chineseConverterType': v}),
          ),
        ),
        ListTile(
          title: const Text('替换规则'),
          trailing: const Icon(Icons.chevron_right),
          onTap: widget.onReplacement,
        ),
        const ReaderSettingsSectionHeader(title: '当前书籍'),
        for (final entry in {
          'useReplaceRule': '启用替换规则',
          'removeSameTitle': '移除重复章节标题',
          'reSegment': '重新分段',
        }.entries)
          SwitchListTile(
            title: Text(entry.value),
            value: book.flag(entry.key, entry.key != 'reSegment'),
            onChanged: (v) =>
                change(() => store.updateBook(widget.bookId, {entry.key: v})),
          ),
        const ReaderSettingsSectionHeader(title: '段评图标'),
        ListTile(
          title: const Text('图标大小'),
          subtitle: Slider(
            value: global.number('paragraphCommentIcon.size', 16).clamp(8, 48),
            min: 8,
            max: 48,
            divisions: 40,
            label: global
                .number('paragraphCommentIcon.size', 16)
                .round()
                .toString(),
            onChanged: (v) => change(
              () => ReaderContentConfig.saveGlobal({
                'paragraphCommentIcon.size': v,
              }),
            ),
          ),
        ),
        SwitchListTile(
          title: const Text('图标跟随正文颜色'),
          value: global.flag('paragraphCommentIcon.followTextColor', true),
          onChanged: (v) => change(
            () => ReaderContentConfig.saveGlobal({
              'paragraphCommentIcon.followTextColor': v,
            }),
          ),
        ),
        ListTile(
          title: const Text('日间图标颜色'),
          onTap: () => color('paragraphCommentIcon.dayColor'),
        ),
        ListTile(
          title: const Text('夜间图标颜色'),
          onTap: () => color('paragraphCommentIcon.nightColor'),
        ),
        if (widget.epub) ...[
          const ReaderSettingsSectionHeader(title: 'EPUB 原书排版'),
          SwitchListTile(
            key: const ValueKey('epub-layout-publisher'),
            title: const Text('原书排版优先'),
            subtitle: Text(
              layout.flag('publisher', false)
                  ? '保留原书样式，可按项关闭以改用应用排版'
                  : '默认使用应用内的字号、字体与排版设置',
            ),
            value: layout.flag('publisher', false),
            onChanged: (v) => change(() async {
              layout = layout.update({'publisher': v});
              await ReaderEpubLayoutPreferences.save(widget.bookId, layout);
            }, epubLayout: true),
          ),
          for (final entry in {
            'font': '字体',
            'size': '字号',
            'color': '颜色',
            'decoration': '背景与装饰',
            'paragraph': '段落样式',
            'title': '标题样式',
            'initial': '首字效果',
          }.entries)
            SwitchListTile(
              key: ValueKey('epub-layout-${entry.key}'),
              title: Text('保留原书${entry.value}'),
              value: layout.flag(entry.key, true),
              onChanged: layout.flag('publisher', false)
                  ? (v) => change(() async {
                      layout = layout.update({entry.key: v});
                      await ReaderEpubLayoutPreferences.save(
                        widget.bookId,
                        layout,
                      );
                    }, epubLayout: true)
                  : null,
            ),
          TextButton(
            onPressed: () => change(() async {
              await ReaderEpubLayoutPreferences.reset(widget.bookId);
              layout = ReaderEpubLayoutPreferences.defaults;
            }, epubLayout: true),
            child: const Text('恢复本书EPUB默认'),
          ),
        ],
      ],
    );
  }
}
