import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/shelf_categories.dart';
import '../home/home_design.dart';
import 'shelf_design.dart';

/// Top-bar horizontal group switcher strip for the bookshelf tab.
///
/// Labels intentionally include counts (`全部 · N`, `<name> · N`, `未分组 · N`)
/// so they never collide with bare group labels (`全部书籍`, `未分类`, `<name>`)
/// inside the non-opaque [showShelfGroupsSheet] modal.
class ShelfGroupStrip extends StatelessWidget {
  const ShelfGroupStrip({
    super.key,
    required this.selected,
    required this.groups,
    required this.counts,
    required this.totalCount,
    required this.unfiledCount,
    required this.onSelect,
    required this.onManage,
  });

  final String selected;
  final Map<String, String> groups;
  final Map<String, int> counts;
  final int totalCount;
  final int unfiledCount;
  final ValueChanged<String> onSelect;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = palette.eink ? palette.ink : HomePalette.accentOf(context);
    final tabs = <({String id, String label})>[
      (id: ShelfCategory.all, label: '全部 · $totalCount'),
      for (final entry in groups.entries)
        (id: entry.key, label: '${entry.value} · ${counts[entry.key] ?? 0}'),
      if (groups.isNotEmpty || selected == ShelfCategory.unfiled)
        (id: ShelfCategory.unfiled, label: '未分组 · $unfiledCount'),
    ];
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.4,
      child: SizedBox(
        key: const Key('shelf-group-strip'),
        height: 36,
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: tabs.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final tab = tabs[index];
                  final active = selected == tab.id;
                  return Semantics(
                    button: true,
                    selected: active,
                    label: tab.label,
                    child: InkWell(
                      key: Key('shelf-group-tab-${tab.id}'),
                      onTap: () => onSelect(tab.id),
                      borderRadius: BorderRadius.circular(
                        ShelfTokens.radiusChip,
                      ),
                      child: AnimatedContainer(
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 140),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: active
                              ? (palette.eink
                                    ? palette.ink
                                    : accent.withValues(alpha: 0.14))
                              : palette.soft,
                          borderRadius: BorderRadius.circular(
                            ShelfTokens.radiusChip,
                          ),
                          border: Border.all(
                            color: active ? accent : palette.line,
                            width: active ? 1 : 0.6,
                          ),
                        ),
                        child: Text(
                          tab.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: active
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: active
                                ? (palette.eink ? palette.canvas : accent)
                                : palette.ink,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: '管理分组',
              child: Semantics(
                button: true,
                label: '管理分组',
                child: InkWell(
                  key: const Key('shelf-group-strip-manage'),
                  onTap: onManage,
                  borderRadius: BorderRadius.circular(ShelfTokens.radiusChip),
                  child: Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: palette.soft,
                      borderRadius: BorderRadius.circular(
                        ShelfTokens.radiusChip,
                      ),
                      border: Border.all(color: palette.line, width: 0.6),
                    ),
                    child: Icon(
                      LucideIcons.sliders_horizontal,
                      size: 14,
                      color: palette.muted,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
