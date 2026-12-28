part of 'library_page.dart';

/// 书架页的页头部分：档案 masthead + 搜索 / 导入 / 更多三动作、一级 tab
/// 分段、L2 工具条，以及编辑态的顶栏与底栏。
mixin _LibraryShelfChrome on _LibraryPageActions {
  /// 档案页头：masthead + 搜索 / 导入 / 更多。三个动作在 360dp、1.4x 字号下
  /// 仍与 masthead 同行（masthead 内部 FittedBox 缩放）。
  Widget _header(BuildContext context) => Row(
    children: [
      const Expanded(
        child: ArchiveMasthead(title: '书架', code: '01 / LIBRARY ARCHIVE'),
      ),
      if (_tab != 1 && _tab != _cachedTabIndex)
        GlassIconButton(
          key: const Key('shelf-in-search-toggle'),
          icon: Icons.manage_search,
          label: '架内搜索',
          onPressed: _toggleShelfSearch,
        ),
      GlassIconButton(
        key: const Key('library-search-button'),
        icon: CupertinoIcons.search,
        label: '搜索',
        onPressed: _openSearch,
      ),
      GlassIconButton(
        key: const Key('library-import-button'),
        icon: CupertinoIcons.arrow_down_doc,
        label: '导入图书',
        onPressed: _importLocalBook,
      ),
      GlassMenuAnchor(
        child: Builder(
          builder: (anchor) => GlassIconButton(
            key: const Key('library-more-button'),
            icon: CupertinoIcons.ellipsis,
            label: '更多',
            onPressed: () => _openMoreMenu(anchor),
          ),
        ),
      ),
    ],
  );

  Widget _desktopArchiveHeader(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 10),
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: _editing
          ? _editBar(context)
          : LayoutBuilder(
              builder: (context, constraints) {
                final showLabels = constraints.maxWidth >= 720;
                return Row(
                  children: [
                    Text(
                      '书架',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: _tabSegments(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (_tab != 1 && _tab != _cachedTabIndex) ...[
                      _desktopShelfAction(
                        key: const Key('shelf-in-search-toggle'),
                        icon: Icons.manage_search,
                        label: '架内搜索',
                        showLabel: showLabels,
                        palette: palette,
                        onPressed: _toggleShelfSearch,
                      ),
                      const SizedBox(width: 8),
                    ],
                    _desktopShelfAction(
                      key: const Key('library-import-button'),
                      icon: CupertinoIcons.arrow_down_doc,
                      label: '导入图书',
                      showLabel: showLabels,
                      palette: palette,
                      onPressed: _importLocalBook,
                    ),
                    const SizedBox(width: 8),
                    GlassMenuAnchor(
                      child: Builder(
                        builder: (anchor) => _desktopShelfAction(
                          key: const Key('library-more-button'),
                          icon: CupertinoIcons.ellipsis,
                          label: '更多',
                          showLabel: showLabels,
                          palette: palette,
                          onPressed: () => _openMoreMenu(anchor),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }

  Widget _desktopShelfAction({
    required Key key,
    required IconData icon,
    required String label,
    required bool showLabel,
    required HomePalette palette,
    required VoidCallback onPressed,
  }) {
    final button = OutlinedButton(
      key: key,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.ink,
        backgroundColor: palette.surface,
        side: BorderSide(color: palette.line),
        padding: EdgeInsets.symmetric(horizontal: showLabel ? 12 : 8),
        minimumSize: const Size(34, 34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: palette.ink),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: palette.ink,
              ),
            ),
          ],
        ],
      ),
    );
    return Tooltip(message: label, child: button);
  }

  /// 一级 tab：书架 / 浏览历史 / 收藏 / 已缓存共用同一切换器。
  ///
  /// dense（issue #478）：这一行只是切换器，不是阅读内容；矮 6dp 换给宫格，
  /// 与经典主题下的一级 tab 行同一套紧凑口径。
  Widget _tabSegments(BuildContext context) => WenkuControls.segments<int>(
    context,
    key: const Key('library-tabs'),
    groupValue: _tab,
    dense: true,
    children: {
      for (var i = 0; i < _tabTitles.length; i++) i: Text(_tabTitles[i]),
    },
    onValueChanged: (value) {
      if (value != null) _selectTab(value);
    },
  );

  /// L2 工具条：分类 / 计数 / 筛选 / 视图。书架 tab 额外带今日已读胶囊；
  /// 浏览历史不排序不筛来源（design #6），只保留分类；收藏 tab 在工具条
  /// 下方加 video/manju 类型筛选。
  Widget _toolbar(int count) => LayoutBuilder(
    builder: (context, constraints) {
      final category = ShelfGroupStore.instance.nameOf(_category);
      final active = _activeFilters;
      if (_tab == 2) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ShelfToolbar(
              category: category,
              count: count,
              activeFilters: active,
              onCategory: _openCategorySheet,
              onFilter: _openFilterSheet,
              onView: () => _openViewSheet(target: ShelfViewTarget.collection),
              categoryKey: const Key('shelf-category'),
              filterKey: const Key('shelf-filter'),
              viewKey: const Key('shelf-view'),
            ),
            // 竖向间距链 10 → 8（issue #478）：工具条与筛选行本来就是
            // 同一组控件，收紧后整块顶部更紧凑，宫格多出 4dp。
            const SizedBox(height: 8),
            _CollectionTypeFilter(
              selected: _collectionFilter,
              onChanged: (value) => setState(() => _collectionFilter = value),
            ),
            _buildShelfSearchBar(2),
            _cacheStatus(),
          ],
        );
      }
      // 360dp 下今日已读胶囊 + 分类 + 计数 + 筛选 + 视图放不进一行；把胶囊
      // 移到工具条上方，工具条本身仍保持上游的窄屏计数换行规则。
      final narrow = constraints.maxWidth < 420;
      final toolbar = ShelfToolbar(
        category: category,
        count: count,
        activeFilters: active,
        leading: _tab == 0 && !narrow
            ? ShelfTodayReadingPill(minutes: _todayMinutes)
            : null,
        onCategory: _openCategorySheet,
        onFilter: _tab == 0 ? _openFilterSheet : null,
        onView: _tab == 0 ? () => _openViewSheet() : null,
        showFilter: _tab == 0,
        showView: _tab == 0,
        categoryKey: const Key('shelf-category'),
        filterKey: const Key('shelf-filter'),
        viewKey: const Key('shelf-view'),
      );
      // 浏览历史不筛来源，不需要缓存扫描状态。
      if (_tab != 0) return toolbar;
      final kindFilter = ShelfKindFilter(
        selected: _shelfKindFilter,
        onChanged: (value) => setState(() => _shelfKindFilter = value),
      );
      final groupStrip = _buildShelfGroupStrip(0);
      final searchBar = _buildShelfSearchBar(0);
      if (!narrow) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            toolbar,
            groupStrip,
            const SizedBox(height: 8),
            kindFilter,
            searchBar,
            _cacheStatus(),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: ShelfTodayReadingPill(minutes: _todayMinutes),
          ),
          const SizedBox(height: 6),
          toolbar,
          groupStrip,
          const SizedBox(height: 8),
          kindFilter,
          searchBar,
          _cacheStatus(),
        ],
      );
    },
  );

  /// 离线缓存扫描状态：完成前提示正在检查，失败时说明筛选暂不可用。
  /// 只有带「来源」筛选的书架 / 收藏 tab 需要它（design §3.5/§7.2）。
  Widget _cacheStatus() {
    if (_cacheScanComplete) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          _cacheScanFailed ? '离线缓存暂不可用' : '正在检查离线缓存…',
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// 编辑态顶部操作栏：全选 / 已选择 N 本 / 完成。
  Widget _editBar(BuildContext context) => SizedBox(
    height: 56,
    child: Row(
      children: [
        GlassTextButton(
          key: const Key('shelf-select-all'),
          compact: true,
          onPressed: _toggleSelectAll,
          child: AppText(_allSelected ? '取消全选' : '全选'),
        ),
        Expanded(
          child: Center(
            child: AppText(
              '已选择 ${_selected.length} $_selectionUnit',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        GlassTextButton(
          key: const Key('shelf-edit-done'),
          compact: true,
          onPressed: _exitEdit,
          child: const AppText('完成'),
        ),
      ],
    ),
  );

  /// 三个 tab 共用分类归属；移出书架可撤销，删除历史仍需确认。
  Widget _editBottomBar(HomePalette palette) {
    final removing = _tab != 1;
    final enabled = _selected.isNotEmpty && !_assigningCategory;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.line, width: .6)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 4,
            vertical: ShelfTokens.spaceXS,
          ),
          child: Row(
            children: [
              if (removing)
                _ShelfBottomAction(
                  key: const Key('shelf-pin-action'),
                  icon: _allSelectedPinned
                      ? LucideIcons.pin_off
                      : LucideIcons.pin,
                  label: _allSelectedPinned ? '取消置顶' : '置顶',
                  color: palette.ink,
                  onTap: enabled ? () => unawaited(_togglePinSelected()) : null,
                ),
              if (removing)
                _ShelfBottomAction(
                  key: const Key('shelf-edit-info-action'),
                  icon: LucideIcons.pencil,
                  label: '编辑信息',
                  color: palette.ink,
                  onTap: enabled && _selected.length == 1
                      ? () => unawaited(_editSelectedBookInfo())
                      : null,
                ),
              if (removing)
                _ShelfBottomAction(
                  key: const Key('shelf-export-action'),
                  icon: LucideIcons.share,
                  label: _selected.length > 1 ? '批量导出' : '导出',
                  color: palette.ink,
                  onTap: enabled && _canExportSelected
                      ? () => unawaited(_exportSelectedBooks())
                      : null,
                ),
              _ShelfBottomAction(
                key: const Key('shelf-move-category-action'),
                icon: LucideIcons.folder,
                label: '移至分类',
                color: palette.ink,
                onTap: enabled ? _moveToCategory : null,
              ),
              _ShelfBottomAction(
                key: Key(
                  removing ? 'shelf-remove-action' : 'history-delete-action',
                ),
                icon: removing ? LucideIcons.bookmark_x : LucideIcons.trash,
                label: removing ? '移出书架' : '删除',
                color: ShelfTokens.deleteRed,
                onTap: !enabled
                    ? null
                    : removing
                    ? _removeFromShelf
                    : _deleteHistory,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
