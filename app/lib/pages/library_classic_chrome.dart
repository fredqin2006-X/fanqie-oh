part of 'library_page.dart';

/// Restored from the pre-archive shelf chrome (f329399). Only action wiring and
/// the compact access to newer filters/groups differ from the original UI.
mixin _LibraryClassicChrome on _LibraryShelfViews {
  bool get _classicHasFilters => _classicHasFiltersForTab(_tab);

  bool _classicHasFiltersForTab(int tab) =>
      _activeFiltersForTab(tab) > 0 ||
      _categoryForTab(tab) != ShelfCategory.all ||
      (tab != 1 && _hasShelfSearch) ||
      (tab == 0 && _shelfKindFilter != null) ||
      (tab == 2 && _collectionFilter != null);

  /// No permanent archive toolbar. Applied filters must nevertheless never be
  /// invisible, including a category selected while the archive was active.
  Widget _classicFilterStatus(HomePalette palette, int tab) => SizedBox(
    // 定高等于 M3 TextButton 默认 40：与 [ShelfTokens.filterStatusHeight]
    // 互为约定，空态锚点按它补偿。
    height: ShelfTokens.filterStatusHeight,
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ShelfTokens.screenPadding,
      ),
      // 辅助功能大字号（iOS 可达 ~3x）下 TextButton 标签固有高度
      // （14 × 3 × 1.43 ≈ 60）会超过 40 定高向行外溢出；钳制 1.3 倍
      // （≈26 < 40）保住定高契约，与 dock 入口的钳制做法一致。
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Row(
          key: const Key('classic-shelf-active-filters'),
          children: [
            Icon(Icons.filter_list, size: 13, color: palette.muted),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                '已筛选${_categoryForTab(tab) == ShelfCategory.all ? '' : ' · ${ShelfGroupStore.instance.nameOf(_categoryForTab(tab))}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: ShelfTokens.subtitle,
                  color: palette.muted,
                ),
              ),
            ),
            TextButton(
              key: const Key('classic-shelf-clear-filters'),
              onPressed: _clearFilters,
              child: const Text('清除筛选'),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _classicEditBar(HomePalette palette) => Container(
    height: ShelfTokens.editBarHeight,
    padding: const EdgeInsets.symmetric(horizontal: ShelfTokens.spaceS),
    decoration: BoxDecoration(
      color: palette.canvas,
      border: Border(bottom: BorderSide(color: palette.line, width: .5)),
    ),
    child: Row(
      children: [
        TextButton(
          key: const Key('shelf-select-all'),
          onPressed: _toggleSelectAll,
          style: TextButton.styleFrom(foregroundColor: palette.ink),
          child: Text(
            _allSelected ? '取消全选' : '全选',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: Center(
            child: Text(
              '已选择 ${_selected.length} $_selectionUnit',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: palette.ink,
              ),
            ),
          ),
        ),
        TextButton(
          key: const Key('shelf-edit-done'),
          onPressed: _exitEdit,
          style: TextButton.styleFrom(
            foregroundColor: HomePalette.accentOf(context),
          ),
          child: const Text(
            '完成',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
}
