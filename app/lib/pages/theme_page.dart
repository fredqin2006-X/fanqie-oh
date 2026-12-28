import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../widgets/app_popup_menu.dart';
import '../services/app_theme.dart';
import '../services/app_theme_style.dart';
import '../services/app_style_tokens.dart';
import '../services/theme_package.dart';
import '../services/theme_package_files.dart';
import 'theme_editor_page.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Built-in app themes share every route and data store. Preview cards use
/// their own theme without changing the surrounding route until selected.
class ThemePage extends StatefulWidget {
  const ThemePage({super.key, this.store});

  final AppThemeStyleStore? store;

  @override
  State<ThemePage> createState() => _ThemePageState();
}

class _ThemePageState extends State<ThemePage> {
  AppThemeStyleStore get _store => widget.store ?? AppThemeStyleStore.instance;
  int _selection = 0;
  bool _transferring = false;
  bool _showBuiltInPreviews = false;
  final _files = ThemePackageFiles();

  Future<void> _transfer({ThemePackage? package}) async {
    if (_transferring || einkModeNotifier.value) return;
    setState(() => _transferring = true);
    try {
      if (package != null) {
        final format = await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            key: const ValueKey('theme-export-format-dialog'),
            title: const Text('选择导出格式'),
            children: [
              SimpleDialogOption(
                key: const ValueKey('theme-export-format-fqapp'),
                onPressed: () => Navigator.pop(context, 'fqapp'),
                child: const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.code_outlined),
                  title: Text('自有格式 (.json)'),
                  subtitle: Text('完整保留全部颜色层级、扩展、图片资源与自定义字体'),
                ),
              ),
              SimpleDialogOption(
                key: const ValueKey('theme-export-format-legado'),
                onPressed: () => Navigator.pop(context, 'legado'),
                child: const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.folder_zip_outlined),
                  title: Text('legado_NG 兼容格式 (.zip)'),
                  subtitle: Text('生成 manifest.json 主题包，支持互通与往返导入'),
                ),
              ),
            ],
          ),
        );
        if (format == null || !mounted) return;
        final exported = format == 'legado'
            ? await _files.exportLegadoZip(package)
            : await _files.exportPackage(package);
        if (exported && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                format == 'legado'
                    ? '已导出 legado_NG 兼容主题包 (.zip)。'
                    : '主题包已导出，包含图片与自定义字体资源。',
              ),
            ),
          );
        }
      } else {
        final outcome = await _files.importPackageWithReport(
          fallbackBaseStyle: _store.value,
        );
        if (outcome == null) return;
        final imported = outcome.package;
        if (!mounted) {
          await _discardImages(imported);
          return;
        }
        final saved = await _store.savePackage(imported, select: true);
        if (!saved) {
          await _discardImages(imported);
          throw const FormatException('未能保存导入的主题，请重试。');
        }
        if (mounted) {
          if (outcome.ignoredCategories.isNotEmpty) {
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                key: const ValueKey('theme-import-ignored-dialog'),
                title: const Text('主题包已导入并使用'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('已导入「${imported.name}」。以下外部主题项当前版本暂不支持，已忽略：'),
                      const SizedBox(height: 10),
                      for (final item in outcome.ignoredCategories)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text('• $item'),
                        ),
                    ],
                  ),
                ),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('知道了'),
                  ),
                ],
              ),
            );
          } else {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('主题包已作为副本导入并使用。')));
          }
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException
                  ? error.message.toString()
                  : '主题文件处理失败，请重试。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<void> _discardImages(ThemePackage package) async {
    final presentation = package.presentation(Brightness.light);
    await _files.discardDraftBackgrounds(
      presentation.allAssetPaths,
      retainedPackages: _store.themes,
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(_store.load());
  }

  Future<void> _select(AppThemeStyle style) async {
    final selection = ++_selection;
    final saved = await _store.select(style);
    if (!mounted || selection != _selection || saved) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('主题已切换，但未能保存。请重试。')));
  }

  Future<void> _edit([ThemePackage? package]) async {
    if (einkModeNotifier.value) return;
    final base =
        package?.baseStyle ??
        await showDialog<AppThemeStyle>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('选择继承的内置主题'),
            children: [
              for (final style in AppThemeStyle.values)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, style),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(style.label),
                  ),
                ),
            ],
          ),
        );
    if (base == null || !mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ThemeEditorPage(store: _store, baseStyle: base, package: package),
      ),
    );
  }

  Future<void> _delete(ThemePackage package) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${package.name}」？'),
        content: Text(
          _store.selectedId == package.id
              ? '删除后将切回${package.baseStyle.label}。'
              : '删除后无法恢复。',
        ),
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
    if (confirmed != true) {
      return;
    }
    final saved = await _store.deletePackage(package.id);
    if (saved) {
      try {
        await _discardImages(package);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('主题已删除，图片清理暂未完成。')));
        }
      }
    }
    if (!saved && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('删除未能保存，请重试。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppStyleTokens.of(context).isClassic;
    final body = ListenableBuilder(
      listenable: Listenable.merge([_store, einkModeNotifier]),
      builder: (context, _) => _ThemeBody(
        selected: _store.value,
        store: _store,
        onEdit: (package) => unawaited(_edit(package)),
        onDelete: (package) => unawaited(_delete(package)),
        onSelect: (style) => unawaited(_select(style)),
        transferring: _transferring,
        showBuiltInPreviews: _showBuiltInPreviews,
        onToggleBuiltInPreviews: () =>
            setState(() => _showBuiltInPreviews = !_showBuiltInPreviews),
        onImport: () => unawaited(_transfer()),
        onExport: (package) => unawaited(_transfer(package: package)),
      ),
    );
    return classic
        ? SettingsScaffold(title: '主题', body: body)
        : ArchiveFeaturePage(
            title: '主题',
            code: 'APPEARANCE / THEME',
            child: body,
          );
  }
}

/// Two miniature screens side by side, so both styles can be compared without
/// scrolling. Narrow or large-text layouts fall back to one column.
class _ThemeBody extends StatelessWidget {
  const _ThemeBody({
    required this.selected,
    required this.onSelect,
    required this.store,
    required this.onEdit,
    required this.onDelete,
    required this.transferring,
    required this.showBuiltInPreviews,
    required this.onToggleBuiltInPreviews,
    required this.onImport,
    required this.onExport,
  });

  final AppThemeStyle selected;
  final ValueChanged<AppThemeStyle> onSelect;
  final AppThemeStyleStore store;
  final void Function(ThemePackage?) onEdit;
  final ValueChanged<ThemePackage> onDelete;
  final bool transferring;
  final bool showBuiltInPreviews;
  final VoidCallback onToggleBuiltInPreviews;
  final VoidCallback onImport;
  final ValueChanged<ThemePackage> onExport;

  @override
  Widget build(BuildContext context) {
    final tokens = AppStyleTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final classic = tokens.isClassic;
    return LayoutBuilder(
      builder: (context, constraints) {
        final gutter = classic ? 16.0 : tokens.pageGutter;
        final available = constraints.maxWidth - gutter * 2;
        final normalText = MediaQuery.textScalerOf(context).scale(14) <= 19;
        final selectedPackage = store.selectedPackage;
        final builtInCards = [
          for (final style in AppThemeStyle.values)
            showBuiltInPreviews
                ? _ThemeChoice(
                    style: style,
                    selected: store.selectedId == null && selected == style,
                    onTap: () => onSelect(style),
                  )
                : _CompactBuiltInChoice(
                    style: style,
                    selected: store.selectedId == null && selected == style,
                    onTap: () => onSelect(style),
                  ),
        ];
        final builtInColumns = !normalText || available < 300 ? 1 : 2;
        final builtInRows = <Widget>[];
        if (builtInColumns == 1) {
          for (var i = 0; i < builtInCards.length; i++) {
            if (i > 0) builtInRows.add(const SizedBox(height: 10));
            builtInRows.add(builtInCards[i]);
          }
        } else {
          for (var i = 0; i < builtInCards.length; i += builtInColumns) {
            if (i > 0) builtInRows.add(const SizedBox(height: 10));
            builtInRows.add(
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var col = 0; col < builtInColumns; col++) ...[
                    if (col > 0) const SizedBox(width: 10),
                    Expanded(
                      child: i + col < builtInCards.length
                          ? builtInCards[i + col]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            );
          }
        }
        return ListView(
          key: const PageStorageKey('theme-selection'),
          padding: EdgeInsets.fromLTRB(
            gutter,
            classic
                ? 12
                : MediaQuery.paddingOf(context).top +
                      FrostedHeader.toolbarHeight +
                      20,
            gutter,
            MediaQuery.paddingOf(context).bottom + 32,
          ),
          children: [
            Text(
              '当前主题',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            _CurrentThemeCard(
              selectedStyle: selected,
              selectedPackage: selectedPackage,
              eink: einkModeNotifier.value,
              onEdit: selectedPackage != null && !einkModeNotifier.value
                  ? () => onEdit(selectedPackage)
                  : null,
            ),
            const SizedBox(height: 18),
            Row(
              key: const ValueKey('theme-my-section'),
              children: [
                Expanded(
                  child: Text(
                    '我的主题',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('theme-create'),
                  onPressed: einkModeNotifier.value ? null : () => onEdit(null),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新建主题'),
                ),
              ],
            ),
            if (einkModeNotifier.value) ...[
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('墨水屏模式不使用自定义主题。退出墨水屏后可新建、编辑和选择。'),
              ),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: einkModeNotifier.value || transferring
                    ? null
                    : onImport,
                icon: const Icon(Icons.file_open_outlined),
                label: Text(transferring ? '正在处理主题文件…' : '导入主题包'),
              ),
            ),
            if (store.themes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  '把喜欢的颜色存成主题，随时换上。',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            for (final package in store.themes)
              _PackageChoice(
                package: package,
                selected: store.selectedId == package.id,
                enabled: !einkModeNotifier.value,
                onTap: () async {
                  final saved = await store.selectPackage(package.id);
                  if (!saved && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('主题已切换，但未能保存。请重试。')),
                    );
                  }
                },
                onEdit: () => onEdit(package),
                onDelete: () => onDelete(package),
                onExport: transferring ? null : () => onExport(package),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '内置主题',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('theme-builtin-preview-toggle'),
                  onPressed: onToggleBuiltInPreviews,
                  child: Text(showBuiltInPreviews ? '收起预览' : '展开预览'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '点选即生效，随时可以换回。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            ...builtInRows,
            const SizedBox(height: 16),
            _Footnote(tokens: tokens),
          ],
        );
      },
    );
  }
}

class _CurrentThemeCard extends StatelessWidget {
  const _CurrentThemeCard({
    required this.selectedStyle,
    required this.selectedPackage,
    required this.eink,
    this.onEdit,
  });

  final AppThemeStyle selectedStyle;
  final ThemePackage? selectedPackage;
  final bool eink;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final outer = Theme.of(context).colorScheme;
    final colors = selectedPackage != null
        ? selectedPackage!.colors(brightness)
        : ThemeColors.fromTheme(
            AppTheme.createTheme(brightness, style: selectedStyle),
          );
    final title = selectedPackage?.name ?? selectedStyle.label;
    final subtitle = selectedPackage != null
        ? '自定义主题 · 基于${selectedPackage!.baseStyle.label}'
        : '内置主题 · ${selectedStyle.description}';
    return Material(
      key: const ValueKey('theme-current-card'),
      color: eink ? outer.surface : colors.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: outer.primary, width: 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: eink ? outer.surface : colors.card,
                borderRadius: BorderRadius.circular(
                  (selectedPackage?.radius ?? 10).clamp(4, 12),
                ),
                border: Border.all(
                  color: eink ? outer.outlineVariant : colors.line,
                ),
              ),
              child: Icon(
                selectedPackage != null
                    ? Icons.palette_outlined
                    : Icons.auto_awesome_outlined,
                color: eink ? outer.onSurface : colors.accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: eink ? outer.onSurface : colors.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: eink ? outer.onSurfaceVariant : colors.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (onEdit != null)
              TextButton(
                key: const ValueKey('theme-current-edit'),
                onPressed: onEdit,
                child: const Text('编辑'),
              ),
          ],
        ),
      ),
    );
  }
}

class _CompactBuiltInChoice extends StatelessWidget {
  const _CompactBuiltInChoice({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final AppThemeStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final outer = Theme.of(context).colorScheme;
    final colors = ThemeColors.fromTheme(
      AppTheme.createTheme(brightness, style: style),
    );
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      label: '${style.label}，${style.description}',
      child: Material(
        color: colors.background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? outer.primary : outer.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('theme-choice-${style.name}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    for (final swatch in [
                      colors.accent,
                      colors.background,
                      colors.card,
                      colors.text,
                    ])
                      Container(
                        width: 12,
                        height: 12,
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          color: swatch,
                          shape: BoxShape.circle,
                          border: Border.all(color: colors.line, width: 0.75),
                        ),
                      ),
                    const Spacer(),
                    if (selected)
                      Icon(
                        key: ValueKey('theme-selected-${style.name}-$selected'),
                        Icons.check_circle,
                        size: 16,
                        color: outer.primary,
                      )
                    else
                      SizedBox(
                        key: ValueKey('theme-selected-${style.name}-$selected'),
                        width: 16,
                        height: 16,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  style.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: colors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  style.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: colors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PackageChoice extends StatelessWidget {
  const _PackageChoice({
    required this.package,
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
    this.onExport,
  });
  final ThemePackage package;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onExport;

  @override
  Widget build(BuildContext context) {
    final colors = package.colors(Theme.of(context).brightness);
    final outer = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        button: true,
        child: Material(
          color: enabled ? colors.background : outer.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? outer.primary : outer.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('theme-package-${package.id}'),
            onTap: enabled ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 48,
                    decoration: BoxDecoration(
                      color: enabled ? colors.card : outer.surface,
                      borderRadius: BorderRadius.circular(
                        package.radius.clamp(0, 12),
                      ),
                    ),
                    child: Icon(
                      Icons.palette_outlined,
                      color: enabled ? colors.accent : outer.onSurface,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          package.name,
                          style: TextStyle(
                            color: enabled ? colors.text : outer.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          package.baseStyle.label,
                          style: TextStyle(
                            fontSize: 12,
                            color: enabled
                                ? colors.muted
                                : outer.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_circle,
                      color: enabled ? colors.accent : outer.onSurface,
                    ),
                  AppPopupMenuButton<String>(
                    tooltip: '管理${package.name}',
                    iconColor: enabled ? colors.text : outer.onSurface,
                    onSelected: (value) {
                      if (value == 'edit') onEdit();
                      if (value == 'delete') onDelete();
                      if (value == 'export') onExport?.call();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'edit',
                        enabled: enabled,
                        child: const AppMenuLabel(LucideIcons.pencil, '编辑'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: AppMenuLabel(
                          LucideIcons.trash,
                          '删除',
                          destructive: true,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'export',
                        enabled: enabled && onExport != null,
                        child: const AppMenuLabel(
                          LucideIcons.file_down,
                          '导出主题包',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThemeChoice extends StatelessWidget {
  const _ThemeChoice({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final AppThemeStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final outer = Theme.of(context);
    final theme = WenkuTheme.create(
      outer.brightness,
      eink: einkModeNotifier.value,
      oled: oledActive(systemBrightness: outer.brightness),
      highContrast: MediaQuery.highContrastOf(context),
      style: style,
    );
    final tokens = AppStyleTokens.forStyle(style);
    final scheme = theme.colorScheme;
    final radius = BorderRadius.circular(
      tokens.isMinimal
          ? 20
          : tokens.isClassic
          ? 16
          : 6,
    );
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: '${style.label}，${style.description}',
      child: Theme(
        data: theme,
        child: Material(
          color: theme.scaffoldBackgroundColor,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected ? outer.colorScheme.primary : outer.dividerColor,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('theme-choice-${style.name}'),
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AspectRatio(
                  aspectRatio: 200 / 276,
                  child: ExcludeSemantics(
                    child: _MiniScreen(style: style, scheme: scheme),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              style.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.circle_outlined,
                            key: ValueKey(
                              'theme-selected-${style.name}-$selected',
                            ),
                            size: 18,
                            color: selected
                                ? outer.colorScheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        style.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A 200×276 miniature of each home screen, scaled to the card. Drawn from
/// blocks rather than screenshots so it follows the live palette (light, dark,
/// OLED, e-ink) and never depends on network images or library data.
class _MiniScreen extends StatelessWidget {
  const _MiniScreen({required this.style, required this.scheme});

  final AppThemeStyle style;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) => MediaQuery.withNoTextScaling(
    child: FittedBox(
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 200,
        height: 276,
        child: switch (style) {
          AppThemeStyle.classic => _ClassicMini(scheme: scheme),
          AppThemeStyle.archive => _ArchiveMini(scheme: scheme),
          AppThemeStyle.minimal => _MinimalMini(scheme: scheme),
          AppThemeStyle.study => _StudyMini(scheme: scheme),
        },
      ),
    ),
  );
}

/// 书斋缩略图：宣纸画布 + 温润圆角卡 + 黛青竖签与进度。
class _StudyMini extends StatelessWidget {
  const _StudyMini({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final ink = scheme.onSurface;
    final muted = scheme.onSurfaceVariant;
    final line = scheme.outlineVariant;
    final accent = scheme.primary;
    BoxDecoration card() => BoxDecoration(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: line, width: 0.7),
    );
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(width: 3, height: 12, color: accent),
                    const SizedBox(width: 6),
                    _Bar(width: 40, height: 5, color: ink),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  decoration: card(),
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      _Cover(
                        width: 26,
                        height: 36,
                        radius: 3,
                        color: accent.withValues(alpha: .18),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Bar(width: 70, height: 4.5, color: ink),
                            const SizedBox(height: 5),
                            _Bar(
                              width: 46,
                              height: 3.5,
                              color: muted.withValues(alpha: .55),
                            ),
                            const SizedBox(height: 7),
                            Container(
                              height: 2.5,
                              color: line,
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: .42,
                                child: Container(color: accent),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      _Cover(
                        width: 50,
                        height: 66,
                        radius: 6,
                        color: scheme.surface,
                        border: line,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  decoration: card(),
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Bar(
                        width: 84,
                        height: 4,
                        color: ink.withValues(alpha: .85),
                      ),
                      const SizedBox(height: 6),
                      _Bar(
                        width: 60,
                        height: 4,
                        color: muted.withValues(alpha: .5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Container(
          height: 24,
          decoration: BoxDecoration(
            color: scheme.surface,
            border: Border(top: BorderSide(color: line, width: 0.7)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              for (var i = 0; i < 4; i++) ...[
                if (i > 0) const Spacer(),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: i == 0 ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: i == 0 ? accent : muted.withValues(alpha: .6),
                      width: 1,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ClassicMini extends StatelessWidget {
  const _ClassicMini({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final ink = scheme.onSurface;
    final muted = scheme.onSurfaceVariant;
    final accent = scheme.primary;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Search capsule, the first thing the old home screen showed.
                Container(
                  height: 24,
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      Icon(Icons.search, size: 11, color: muted),
                      const SizedBox(width: 5),
                      _Bar(
                        width: 54,
                        height: 4,
                        color: muted.withValues(alpha: .45),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Bar(
                            width: i == 0 ? 20 : 16,
                            height: 5,
                            color: i == 0 ? ink : muted.withValues(alpha: .5),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 12,
                            height: 2,
                            color: i == 0 ? accent : Colors.transparent,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                // Text-only continue row: no cover, exactly like the old build.
                _Bar(width: 92, height: 5, color: ink),
                const SizedBox(height: 5),
                _Bar(width: 60, height: 4, color: muted.withValues(alpha: .55)),
                const SizedBox(height: 12),
                Text(
                  '排行榜',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      _Cover(
                        width: 40,
                        height: 54,
                        radius: 8,
                        color: accent.withValues(alpha: .09 + i * .04),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      _Cover(
                        width: 46,
                        height: 58,
                        radius: 8,
                        color: scheme.surface,
                        border: scheme.outlineVariant,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        // The old dock: four flat destinations, orange selection.
        Container(
          height: 26,
          color: scheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              for (var i = 0; i < 4; i++) ...[
                if (i > 0) const Spacer(),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: i == 0 ? accent : muted.withValues(alpha: .45),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(height: 3),
                    _Bar(
                      width: 10,
                      height: 2.5,
                      color: i == 0 ? accent : muted.withValues(alpha: .35),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ArchiveMini extends StatelessWidget {
  const _ArchiveMini({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final ink = scheme.onSurface;
    final muted = scheme.onSurfaceVariant;
    final line = scheme.outlineVariant;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'FANQIE OH',
                  style: TextStyle(
                    fontSize: 8,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.2,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 5),
                Container(height: 1, color: ink),
                const SizedBox(height: 7),
                Text(
                  '01 / READING',
                  style: TextStyle(
                    fontSize: 5.5,
                    letterSpacing: 1.2,
                    color: muted,
                  ),
                ),
                const SizedBox(height: 7),
                Container(
                  height: 68,
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    border: Border.all(color: line),
                  ),
                  padding: const EdgeInsets.all(7),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Cover(
                        width: 36,
                        height: 52,
                        radius: 2,
                        color: scheme.surfaceContainerHigh,
                      ),
                      const SizedBox(width: 7),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 4),
                          _Bar(width: 62, height: 5, color: ink),
                          const SizedBox(height: 6),
                          _Bar(width: 46, height: 3.5, color: muted),
                          const SizedBox(height: 5),
                          _Bar(width: 30, height: 3.5, color: muted),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Container(height: 1, color: line),
                const SizedBox(height: 7),
                for (var i = 0; i < 3; i++) ...[
                  if (i > 0) const SizedBox(height: 7),
                  Row(
                    children: [
                      _Cover(
                        width: 20,
                        height: 28,
                        radius: 2,
                        color: scheme.surfaceContainerHigh,
                      ),
                      const SizedBox(width: 7),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Bar(width: 68, height: 4, color: ink),
                          const SizedBox(height: 5),
                          _Bar(width: 44, height: 3.5, color: muted),
                        ],
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        // The archive dock floats as a glass capsule above the page.
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: Container(
            height: 24,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: line),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (var i = 0; i < 4; i++) ...[
                  if (i > 0) const Spacer(),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: i == 0 ? ink : muted.withValues(alpha: .35),
                      borderRadius: BorderRadius.circular(i == 0 ? 2 : 4),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MinimalMini extends StatelessWidget {
  const _MinimalMini({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final ink = scheme.onSurface;
    final muted = scheme.onSurfaceVariant;
    final line = scheme.outlineVariant;
    final accent = scheme.primary;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 极简顶栏：纯白细描边搜索框 + 同款功能轻按钮
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        height: 22,
                        decoration: BoxDecoration(
                          color: scheme.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: line, width: 0.7),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        child: Row(
                          children: [
                            Icon(Icons.search, size: 10, color: muted),
                            const SizedBox(width: 5),
                            _Bar(
                              width: 54,
                              height: 3.5,
                              color: muted.withValues(alpha: .45),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: line, width: 0.7),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // 极简频道条：浮起纯白细边胶囊选中态
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: line, width: 0.7),
                      ),
                      child: _Bar(width: 18, height: 3.5, color: ink),
                    ),
                    const SizedBox(width: 10),
                    _Bar(
                      width: 16,
                      height: 3.5,
                      color: muted.withValues(alpha: .5),
                    ),
                    const SizedBox(width: 10),
                    _Bar(
                      width: 16,
                      height: 3.5,
                      color: muted.withValues(alpha: .5),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                // 分组白卡 1（概览 / 继续阅读）
                Container(
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: line, width: 0.7),
                  ),
                  padding: const EdgeInsets.all(7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Bar(
                        width: 48,
                        height: 3,
                        color: muted.withValues(alpha: .55),
                      ),
                      const SizedBox(height: 5),
                      _Bar(width: 88, height: 4.5, color: ink),
                      const SizedBox(height: 7),
                      Container(
                        height: 2.5,
                        decoration: BoxDecoration(
                          color: line,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: 0.56,
                          child: Container(
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                // 分组白卡 2（标准分组列表卡片 + 缩进分隔线）
                Container(
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: line, width: 0.7),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < 3; i++) ...[
                        if (i > 0)
                          Padding(
                            padding: const EdgeInsets.only(left: 24),
                            child: Container(height: 0.6, color: line),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6.5,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(
                                    color: muted.withValues(alpha: .8),
                                    width: 1,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 7),
                              _Bar(
                                width: i == 0 ? 52 : (i == 1 ? 42 : 60),
                                height: 4,
                                color: ink.withValues(alpha: .85),
                              ),
                              const Spacer(),
                              Icon(
                                Icons.chevron_right,
                                size: 9,
                                color: muted.withValues(alpha: .55),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                // 分组白卡 3（系统区 2 行分组卡）
                Container(
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: line, width: 0.7),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < 2; i++) ...[
                        if (i > 0)
                          Padding(
                            padding: const EdgeInsets.only(left: 24),
                            child: Container(height: 0.6, color: line),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6.5,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 9,
                                height: 9,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(
                                    color: muted.withValues(alpha: .8),
                                    width: 1,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 7),
                              _Bar(
                                width: i == 0 ? 38 : 30,
                                height: 4,
                                color: ink.withValues(alpha: .85),
                              ),
                              const Spacer(),
                              Icon(
                                Icons.chevron_right,
                                size: 9,
                                color: muted.withValues(alpha: .55),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        // 贴底极简纯白细边底栏
        Container(
          height: 24,
          decoration: BoxDecoration(
            color: scheme.surface,
            border: Border(top: BorderSide(color: line, width: 0.7)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              for (var i = 0; i < 4; i++) ...[
                if (i > 0) const Spacer(),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(
                          color: i == 0 ? accent : muted.withValues(alpha: .55),
                          width: 1.1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    _Bar(
                      width: 9,
                      height: 2,
                      color: i == 0 ? accent : muted.withValues(alpha: .4),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.width, required this.height, required this.color});

  final double width;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(height / 2),
    ),
  );
}

class _Cover extends StatelessWidget {
  const _Cover({
    required this.width,
    required this.height,
    required this.radius,
    required this.color,
    this.border,
  });

  final double width;
  final double height;
  final double radius;
  final Color color;
  final Color? border;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: border == null ? null : Border.all(color: border!),
    ),
  );
}

class _Footnote extends StatelessWidget {
  const _Footnote({required this.tokens});

  final AppStyleTokens tokens;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.isMinimal ? scheme.surface : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(
          tokens.isMinimal
              ? 16
              : tokens.isClassic
              ? 12
              : 4,
        ),
        border: tokens.isMinimal
            ? Border.all(color: scheme.outlineVariant, width: 0.6)
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 15, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '经典主题保留老版首页、封面书架与阅读统计；档案主题提供纸面留白与档案编号；'
              '极简主题采用素净中性灰底、纯白分组卡片与贴底极简底栏；'
              '书斋主题以宣纸暖底、黛青点缀与温润圆角营造书房氛围。'
              '阅读配色、明暗、OLED 与墨水屏在「外观」中单独设置。',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
