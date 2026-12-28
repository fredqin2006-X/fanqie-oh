import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../pages/legado_book_pages.dart';
import '../pages/legado_source_manager_page.dart';
import '../pages/plugin_manager_page.dart';
import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';
import 'home/home_design.dart';
import 'home/home_hero.dart';

/// Compact first-class book source switcher for the home and search bars.
class BookSourceSwitcherChip extends StatelessWidget {
  const BookSourceSwitcherChip({
    super.key,
    this.embedded = false,
    this.inline = false,
    this.onChanged,
  });

  final bool embedded;

  /// When true, renders borderless inside a parent search bar container
  /// instead of drawing its own bordered capsule.
  final bool inline;

  /// Called after a different book source is selected.
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PluginManager.instance,
        LegadoSourceStore.instance,
      ]),
      builder: (context, _) {
        final activeLegado = LegadoSourceStore.instance.activeSource;
        final activePlugin = PluginManager.instance.activePlugin;
        final palette = HomePalette.of(context);
        final minimal = palette.isMinimal;
        final usesDefaultSource = activeLegado == null && activePlugin == null;
        final compactEmbedded = embedded && usesDefaultSource;
        final height = embedded
            ? HomeHero.searchBarHeight
            : minimal
            ? 44.0
            : 40.0;
        final radius = embedded
            ? HomeHero.searchBarRadius
            : minimal
            ? 16.0
            : 20.0;
        final border = inline
            ? null
            : embedded || minimal
            ? Border.all(color: palette.line, width: embedded ? 0.8 : 0.6)
            : null;

        final isLegado = activeLegado != null;
        final isPlugin = !isLegado && activePlugin != null;
        final label =
            activeLegado?.bookSourceName ?? activePlugin?.name ?? '默认书源';
        final icon = isLegado
            ? LucideIcons.code_xml
            : (isPlugin
                  ? (activePlugin.isOfficial
                        ? LucideIcons.badge_check
                        : LucideIcons.layers)
                  : LucideIcons.book_open);

        void openSwitcher() {
          showBookSourceSwitcherSheet(context, onSourceChanged: onChanged);
        }

        return Semantics(
          button: true,
          label: '当前书源：$label，切换书源',
          onTap: openSwitcher,
          excludeSemantics: true,
          child: GestureDetector(
            key: const Key('home_source_switcher_button'),
            behavior: HitTestBehavior.opaque,
            onTap: openSwitcher,
            child: Container(
              width: compactEmbedded ? height : null,
              height: inline ? double.infinity : height,
              padding: compactEmbedded
                  ? EdgeInsets.zero
                  : inline
                  ? const EdgeInsetsDirectional.only(start: 10, end: 8)
                  : EdgeInsets.symmetric(
                      horizontal: embedded
                          ? 8
                          : minimal
                          ? 12
                          : 10,
                    ),
              decoration: inline
                  ? null
                  : BoxDecoration(
                      color: palette.searchBar,
                      borderRadius: BorderRadius.circular(radius),
                      border: border,
                    ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: compactEmbedded
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(
                    icon,
                    size: embedded || minimal ? 16 : 15,
                    color: embedded
                        ? palette.ink
                        : minimal
                        ? palette.muted
                        : palette.ink,
                  ),
                  SizedBox(
                    width: compactEmbedded
                        ? 2
                        : embedded
                        ? 4
                        : 5,
                  ),
                  if (!compactEmbedded)
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: embedded || minimal
                              ? FontWeight.w500
                              : null,
                          color: palette.ink,
                        ),
                      ),
                    ),
                  if (embedded) ...[
                    const SizedBox(width: 3),
                    Icon(
                      LucideIcons.chevron_down,
                      size: 11,
                      color: palette.muted,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> showBookSourceSwitcherSheet(
  BuildContext context, {
  VoidCallback? onSourceChanged,
}) async {
  var pluginInitFailed = false;
  var legadoInitFailed = false;
  await Future.wait([
    PluginManager.instance.init().catchError((Object _) {
      pluginInitFailed = true;
    }),
    LegadoSourceStore.instance.init().catchError((Object _) {
      legadoInitFailed = true;
    }),
  ]);
  if (!context.mounted) return;

  void notifySourceChanged(bool changed) {
    if (!changed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onSourceChanged?.call();
    });
  }

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (ctx, setSheetState) => ListenableBuilder(
          listenable: Listenable.merge([
            PluginManager.instance,
            LegadoSourceStore.instance,
          ]),
          builder: (ctx, _) {
            final activeLegado = LegadoSourceStore.instance.activeSource;
            final activePlugin = PluginManager.instance.activePlugin;
            final enabledPlugins = PluginManager.instance.plugins
                .where(
                  (p) =>
                      p.enabled &&
                      !p.isRevoked &&
                      !PluginManager.instance.isPluginCorrupted(p),
                )
                .toList(growable: false);
            final enabledLegado = LegadoSourceStore.instance.enabledSources;
            final cs = Theme.of(ctx).colorScheme;
            final heading = Theme.of(ctx).textTheme.labelLarge?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            );
            final current = Text(
              '当前',
              style: Theme.of(
                ctx,
              ).textTheme.labelLarge?.copyWith(color: cs.primary),
            );
            final failedLabels = <String>[
              if (pluginInitFailed) '插件书源',
              if (legadoInitFailed) '社区书源',
            ];

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '切换书源',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (failedLabels.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Container(
                            key: const ValueKey('book-source-init-warning'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: cs.errorContainer.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${failedLabels.join('、')}加载失败，内置书源不受影响。',
                                    style: Theme.of(ctx).textTheme.bodySmall
                                        ?.copyWith(color: cs.onErrorContainer),
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey('book-source-init-retry'),
                                  onPressed: () async {
                                    var nextPluginFailed = false;
                                    var nextLegadoFailed = false;
                                    await Future.wait([
                                      if (pluginInitFailed)
                                        PluginManager.instance
                                            .init()
                                            .catchError((Object _) {
                                              nextPluginFailed = true;
                                            }),
                                      if (legadoInitFailed)
                                        LegadoSourceStore.instance
                                            .init()
                                            .catchError((Object _) {
                                              nextLegadoFailed = true;
                                            }),
                                    ]);
                                    if (!ctx.mounted) return;
                                    setSheetState(() {
                                      pluginInitFailed = nextPluginFailed;
                                      legadoInitFailed = nextLegadoFailed;
                                    });
                                  },
                                  child: const Text('重试'),
                                ),
                              ],
                            ),
                          ),
                        ],
                        Wrap(
                          spacing: 4,
                          children: [
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(sheetCtx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        const LegadoSourceManagerPage(),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.code, size: 17),
                              label: const Text('社区书源管理'),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(sheetCtx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) => const PluginManagerPage(),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.tune, size: 17),
                              label: const Text('插件管理'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          tileColor:
                              activePlugin == null && activeLegado == null
                              ? cs.primaryContainer.withValues(alpha: 0.45)
                              : null,
                          leading: const Icon(Icons.menu_book_outlined),
                          title: const Text('内置默认（番茄）'),
                          subtitle: const Text('首页 / 搜索 / 分类 / 榜单 / 详情 / 评论'),
                          trailing: activePlugin == null && activeLegado == null
                              ? current
                              : null,
                          onTap: () async {
                            final changed =
                                activePlugin != null || activeLegado != null;
                            await PluginManager.instance.setActiveSource(null);
                            await LegadoSourceStore.instance.setActiveSource(
                              null,
                            );
                            if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            notifySourceChanged(changed);
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                          child: Text('插件书源（WASM）', style: heading),
                        ),
                        if (enabledPlugins.isNotEmpty)
                          for (final plugin in enabledPlugins)
                            ListTile(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              tileColor:
                                  activeLegado == null &&
                                      activePlugin?.id == plugin.id
                                  ? cs.primaryContainer.withValues(alpha: 0.45)
                                  : null,
                              leading: Icon(
                                plugin.isOfficial
                                    ? Icons.verified_outlined
                                    : Icons.extension_outlined,
                              ),
                              title: Text(plugin.name),
                              subtitle: Text(
                                '${plugin.publisherTrustLabel} · v${plugin.version}\n'
                                '${plugin.capabilityLabels.isEmpty ? '未声明能力' : plugin.capabilityLabels.join('、')}',
                              ),
                              trailing:
                                  activeLegado == null &&
                                      activePlugin?.id == plugin.id
                                  ? current
                                  : null,
                              onTap: () async {
                                final changed =
                                    activeLegado != null ||
                                    activePlugin?.id != plugin.id;
                                await PluginManager.instance.setActiveSource(
                                  plugin.id,
                                );
                                await LegadoSourceStore.instance
                                    .setActiveSource(null);
                                if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                                notifySourceChanged(changed);
                              },
                            )
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text(
                              '暂无已启用的插件，可前往「插件管理」导入 ZIP。',
                              style: Theme.of(ctx).textTheme.bodySmall
                                  ?.copyWith(color: cs.onSurfaceVariant),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                          child: Text('社区书源（Legado JSON）', style: heading),
                        ),
                        if (enabledLegado.isEmpty)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.add_circle_outline),
                            title: const Text('导入社区书源'),
                            subtitle: const Text('支持文件 / 剪贴板 / URL / 二维码图片'),
                            onTap: () {
                              Navigator.pop(sheetCtx);
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      const LegadoSourceManagerPage(),
                                ),
                              );
                            },
                          )
                        else ...[
                          for (final src in enabledLegado)
                            ListTile(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              tileColor:
                                  activeLegado?.bookSourceUrl ==
                                      src.bookSourceUrl
                                  ? cs.secondaryContainer.withValues(alpha: 0.5)
                                  : null,
                              leading: const Icon(Icons.code),
                              title: Text(src.bookSourceName),
                              subtitle: Text(
                                [
                                  'Legado',
                                  if (src.supportsSearch) '搜索',
                                  if (src.supportsExplore) '发现',
                                  if (src.bookSourceGroup.isNotEmpty)
                                    src.bookSourceGroup,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing:
                                  activeLegado?.bookSourceUrl ==
                                      src.bookSourceUrl
                                  ? current
                                  : null,
                              onTap: () async {
                                final changed =
                                    activePlugin != null ||
                                    activeLegado?.bookSourceUrl !=
                                        src.bookSourceUrl;
                                await LegadoSourceStore.instance
                                    .setActiveSource(src.bookSourceUrl);
                                await PluginManager.instance.setActiveSource(
                                  null,
                                );
                                if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                                notifySourceChanged(changed);
                              },
                            ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () {
                                Navigator.pop(sheetCtx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) => const LegadoSearchPage(),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.manage_search, size: 18),
                              label: const Text('Legado 全源聚合搜索'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}
