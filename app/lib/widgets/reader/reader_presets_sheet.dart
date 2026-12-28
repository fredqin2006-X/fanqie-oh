import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../app_popup_menu.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_style_store.dart';
import '../system_insets_scope.dart';
import 'reader_theme.dart';

Future<void> showReaderPresetsSheet(
  BuildContext context, {
  required String bookId,
  required ReaderPreferences preferences,
  required ValueChanged<ReaderPreferences> onChanged,
}) async {
  final store = ReaderStyleStore.instance;
  await store.load();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => RawSystemInsets(
      child: _ReaderPresets(
        bookId: bookId,
        preferences: preferences,
        onChanged: onChanged,
      ),
    ),
  );
}

class _ReaderPresets extends StatefulWidget {
  const _ReaderPresets({
    required this.bookId,
    required this.preferences,
    required this.onChanged,
  });
  final String bookId;
  final ReaderPreferences preferences;
  final ValueChanged<ReaderPreferences> onChanged;
  @override
  State<_ReaderPresets> createState() => _ReaderPresetsState();
}

class _ReaderPresetsState extends State<_ReaderPresets> {
  final store = ReaderStyleStore.instance;
  late ReaderPreferences current = widget.preferences;
  String? error;
  Future<void> run(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) setState(() => error = null);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<String?> name(String title, [String initial = '']) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result == null || result.isEmpty ? null : result;
  }

  Future<void> apply() async {
    current = await store.resolve(widget.bookId, current);
    widget.onChanged(current);
  }

  Future<void> export(String? id) async {
    final text = store.exportJson(id: id);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('导出排版预设'),
        content: SizedBox(
          width: 520,
          height: 300,
          child: SingleChildScrollView(child: SelectableText(text)),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('复制 JSON'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> import() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '排版 JSON',
          extensions: ['json'],
          mimeTypes: ['application/json'],
          uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
        ),
      ],
    );
    if (file != null) {
      await store.importJson(await file.readAsString());
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * .85,
    child: Column(
      children: [
        ListTile(
          title: const Text('排版预设'),
          trailing: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ),
        SwitchListTile(
          title: const Text('本书独立排版'),
          subtitle: const Text('关闭后保存独立样式，再开启可恢复'),
          value:
              store.book(widget.bookId).values['independentReadStyle'] is Map,
          onChanged: (enabled) => run(() async {
            current = await store.setIndependent(
              widget.bookId,
              enabled,
              current,
            );
            widget.onChanged(current);
          }),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: ListView(
            children: [
              for (final preset in store.presets)
                ListTile(
                  key: ValueKey('reader-preset-${preset.id}'),
                  leading: Icon(
                    store.readStyleSelect == preset.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  title: Text(preset.name),
                  subtitle: Text(
                    '${preset.preferences.themePreset.label} · 正文 ${formatReaderHexColor(preset.preferences.effectiveTextColor)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onTap: () => run(() async {
                    current = await store.select(
                      preset.id,
                      bookId: widget.bookId,
                      current: current,
                    );
                    widget.onChanged(current);
                  }),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color:
                              preset.preferences.contrastReferenceBackground ??
                              preset.preferences.themePreset.backgroundColor,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: preset.preferences.themePreset.borderColor,
                          ),
                        ),
                        child: Text(
                          '文',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: preset.preferences.effectiveTextColor,
                          ),
                        ),
                      ),
                      AppPopupMenuButton<String>(
                        onSelected: (action) => run(() async {
                          switch (action) {
                            case 'rename':
                              final label = await name('重命名', preset.name);
                              if (label != null) {
                                await store.rename(preset.id, label);
                              }
                            case 'copy':
                              final label = await name(
                                '复制预设',
                                '${preset.name} 副本',
                              );
                              if (label != null) {
                                await store.duplicate(preset.id, label);
                                await apply();
                              }
                            case 'delete':
                              await store.delete(preset.id);
                              await apply();
                            case 'restore':
                              await store.restoreCurrent(preset.id);
                              await apply();
                            case 'export':
                              await export(preset.id);
                          }
                        }),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'rename',
                            child: AppMenuLabel(LucideIcons.square_pen, '重命名'),
                          ),
                          PopupMenuItem(
                            value: 'copy',
                            child: AppMenuLabel(LucideIcons.copy, '复制'),
                          ),
                          PopupMenuItem(
                            value: 'export',
                            child: AppMenuLabel(LucideIcons.file_down, '导出'),
                          ),
                          PopupMenuItem(
                            value: 'restore',
                            child: AppMenuLabel(
                              LucideIcons.rotate_ccw,
                              '恢复此预设默认',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: AppMenuLabel(
                              LucideIcons.trash,
                              '删除',
                              destructive: true,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: () => run(() async {
                final label = await name('新建预设');
                if (label != null) {
                  await store.create(label, current);
                  await apply();
                }
              }),
              child: const Text('新建'),
            ),
            TextButton(
              onPressed: () => run(import),
              child: const Text('从文件导入'),
            ),
            TextButton(
              onPressed: () => run(() => export(null)),
              child: const Text('导出全部'),
            ),
            TextButton(
              onPressed: () => run(() async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('恢复全部预设？'),
                    content: const Text('只重建预设列表。人物、规则及本书保存的独立样式会保留。'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('恢复'),
                      ),
                    ],
                  ),
                );
                if (confirmed == true) {
                  await store.restoreAll();
                  await apply();
                }
              }),
              child: const Text('恢复全部默认'),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    ),
  );
}
