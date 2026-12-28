part of 'library_page.dart';

/// Shared building blocks for the three classic shelf header arrangements.
///
/// [ClassicShelfHeaderStyle] changes only which rows receive these controls
/// and in what order. Data, callbacks, keys and visual tokens stay in one
/// place so a fix in one style cannot drift from the other two.
mixin _LibraryClassicHeader on _LibraryClassicChrome {
  ClassicShelfHeaderStyle get _classicHeaderStyle =>
      ClassicShelfHeaderPreferences.instance.value;

  int get _classicShelfTotal {
    var total = 0;
    for (final entry in _shelf) {
      if (DramaFeaturePreferences.allowsKind(entry.item.kind)) total++;
    }
    return total;
  }

  bool get _classicHasCustomGroups {
    final store = ShelfGroupStore.instance;
    return store.isReady && store.groups.isNotEmpty;
  }

  bool get _classicFilterPanelOpen =>
      _classicFilterExpanded && _tab != 1 && _tab != _cachedTabIndex;

  void _toggleClassicFilterPanel() {
    if (_tab == 1 || _tab == _cachedTabIndex) return;
    setState(() => _classicFilterExpanded = !_classicFilterExpanded);
  }

  void _resetClassicFilters() {
    unawaited(_clearFilters());
  }

  /// Pure-icon top action shared by all three arrangements.
  Widget _classicActionIcon({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color? color,
    bool active = false,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      foregroundColor: active ? HomePalette.accentOf(context) : color,
      minimumSize: const Size(36, 44),
      padding: const EdgeInsets.all(6),
      tapTargetSize: MaterialTapTargetSize.padded,
    ),
    icon: Icon(icon, size: 21),
  );

  Widget _classicInSearchToggle(HomePalette palette) => _classicActionIcon(
    key: const Key('shelf-in-search-toggle'),
    icon: Icons.manage_search,
    tooltip: '架内搜索',
    active: _shelfSearchOpen || _hasShelfSearch,
    color: palette.ink,
    onPressed: _toggleShelfSearch,
  );

  Widget _classicStoreSearchAction(HomePalette palette) {
    if (isWindowsDesktop && DesktopShellScope.hasFrameOf(context)) {
      return const SizedBox.shrink();
    }
    return _classicActionIcon(
      key: const Key('library-search-button'),
      icon: LucideIcons.search,
      tooltip: '书城搜索',
      color: palette.ink,
      onPressed: _openSearch,
    );
  }

  Widget _classicMoreAction(HomePalette palette) =>
      AppPopupMenuButton<_ClassicMenuAction>(
        key: const Key('library-more-button'),
        tooltip: '更多',
        color: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.line, width: .6),
        ),
        eink: palette.eink,
        onSelected: _handleClassicMenu,
        itemBuilder: (context) => [
          for (final action in _ClassicMenuAction.values)
            if (action != _ClassicMenuAction.filter || _tab != 1)
              PopupMenuItem(
                key: Key('library-menu-${action.name}'),
                value: action,
                enabled: action.layout != null
                    ? action.layout != _classicLayout.value
                    : action == _ClassicMenuAction.clearHistory
                    ? _browseHistory.isNotEmpty
                    : action == _ClassicMenuAction.clearFilters
                    ? _classicHasFilters
                    : action == _ClassicMenuAction.edit
                    ? _visibleEntries.isNotEmpty
                    : true,
                child: AppMenuLabel(
                  action.icon,
                  action.label,
                  selected: action.layout == null
                      ? null
                      : action.layout == _classicLayout.value,
                  destructive:
                      action == _ClassicMenuAction.clearHistory &&
                      _browseHistory.isNotEmpty,
                ),
              ),
        ],
        child: SizedBox(
          width: 36,
          height: 44,
          child: Center(
            child: Icon(LucideIcons.ellipsis, size: 21, color: palette.ink),
          ),
        ),
      );

  Widget _classicHeaderActions(HomePalette palette) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (_classicHeaderStyle != ClassicShelfHeaderStyle.minimal &&
          _tab != 1 &&
          _tab != _cachedTabIndex)
        _classicInSearchToggle(palette),
      _classicStoreSearchAction(palette),
      _classicMoreAction(palette),
    ],
  );

  Widget _classicHeaderGroupTrigger(
    HomePalette palette, {
    required int tab,
    bool showCount = true,
  }) {
    final category = _categoryForTab(tab);
    final label = ShelfGroupStore.instance.nameOf(category);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 148),
      child: _ClassicGroupChip(
        key: const Key('shelf-group-chip'),
        label: label,
        count: showCount && tab == 0 ? _classicShelfTotal : null,
        active: category != ShelfCategory.all,
        palette: palette,
        showChevron: true,
        onTap: () => unawaited(_openCategorySheet()),
      ),
    );
  }

  Widget _classicTodayText(HomePalette palette, {bool short = false}) => Text(
    short ? '今日 $_todayMinutes 分' : '今日已读$_todayMinutes分钟',
    style: TextStyle(
      fontSize: ShelfTokens.subtitle,
      fontWeight: FontWeight.w400,
      color: palette.muted,
    ),
  );

  Widget _classicFilterToggle(
    HomePalette palette, {
    bool showCount = true,
    bool filled = false,
  }) {
    final activeCount = _activeFilters;
    final selected = activeCount > 0 || _classicFilterExpanded;
    final label = showCount && activeCount > 0 ? '筛选 · $activeCount' : '筛选';
    return _ClassicToolbarPill(
      key: const Key('classic-shelf-filter-toggle'),
      palette: palette,
      active: filled && selected,
      onTap: _toggleClassicFilterPanel,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.tune,
            size: ShelfTokens.iconInline,
            color: selected ? HomePalette.accentOf(context) : palette.muted,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: ShelfTokens.subtitle,
              fontWeight: FontWeight.w500,
              color: selected ? HomePalette.accentOf(context) : palette.ink,
            ),
          ),
        ],
      ),
    );
  }

  Widget _classicFilterIconToggle(HomePalette palette) {
    final selected = _activeFilters > 0 || _classicFilterExpanded;
    return IconButton(
      key: const Key('classic-shelf-filter-toggle'),
      tooltip: '排序与筛选',
      onPressed: _toggleClassicFilterPanel,
      style: IconButton.styleFrom(
        minimumSize: const Size(34, 40),
        padding: const EdgeInsets.all(6),
        backgroundColor: selected
            ? HomePalette.accentOf(context).withValues(alpha: .12)
            : Colors.transparent,
        foregroundColor: selected
            ? HomePalette.accentOf(context)
            : palette.muted,
      ),
      icon: const Icon(Icons.tune, size: 18),
    );
  }

  Widget _classicGroupIconAction(HomePalette palette) {
    final category = _categoryForTab(_tab);
    final selected = category != ShelfCategory.all;
    return IconButton(
      key: const Key('shelf-group-icon'),
      tooltip: '书架分组：${ShelfGroupStore.instance.nameOf(category)}',
      onPressed: () => unawaited(_openCategorySheet()),
      style: IconButton.styleFrom(
        minimumSize: const Size(34, 40),
        padding: const EdgeInsets.all(6),
        backgroundColor: selected
            ? HomePalette.accentOf(context).withValues(alpha: .12)
            : Colors.transparent,
        foregroundColor: selected
            ? HomePalette.accentOf(context)
            : palette.muted,
      ),
      icon: const Icon(LucideIcons.folder, size: 18),
    );
  }

  Widget _classicLayoutControl(HomePalette palette) =>
      _classicHeaderStyle == ClassicShelfHeaderStyle.pills ||
          (!isWindowsDesktop && MediaQuery.sizeOf(context).width < 600)
      ? _ClassicLayoutPicker(
          current: _classicLayout.value,
          palette: palette,
          onChanged: _setClassicLayout,
        )
      : _ClassicLayoutSegments(
          current: _classicLayout.value,
          palette: palette,
          onChanged: _setClassicLayout,
        );

  Widget _classicCollectionFilters(HomePalette palette) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final (value, label) in const [
        (null, '全部'),
        ('video', '短剧'),
        ('manju', '漫剧'),
      ])
        HomeChip(
          key: Key('library-collection-filter-${value ?? 'all'}'),
          label: label,
          selected: _collectionFilter == value,
          onTap: () => setState(() => _collectionFilter = value),
        ),
    ],
  );

  /// Content-type row. [pills] selects the compact capsule styling used by
  /// style C; [plain] selects the text-channel styling used by style B.
  Widget _classicKindSelector(
    HomePalette palette, {
    bool pills = false,
    bool plain = false,
  }) {
    final entries = <(String?, String)>[
      for (final entry in ShelfKindFilter.labels.entries)
        if (DramaFeaturePreferences.allowsKind(entry.key))
          (entry.key, entry.value),
    ];
    if (pills) {
      final total = _classicShelfTotal;
      final selectedBg = palette.eink
          ? palette.ink
          : HomePalette.accentOf(context).withValues(alpha: .13);
      return SingleChildScrollView(
        key: const Key('classic-shelf-kind-strip'),
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (index, entry) in entries.indexed) ...[
              if (index > 0) const SizedBox(width: 6),
              _ClassicKindPill(
                key: Key('library-shelf-kind-${entry.$1 ?? 'all'}'),
                label: entry.$1 == null ? '全部 · $total' : entry.$2,
                selected: _shelfKindFilter == entry.$1,
                palette: palette,
                selectedBg: selectedBg,
                onTap: () => setState(() => _shelfKindFilter = entry.$1),
              ),
            ],
          ],
        ),
      );
    }
    if (plain) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (index, entry) in entries.indexed) ...[
              if (index > 0) const SizedBox(width: 14),
              _ClassicKindTab(
                key: Key('library-shelf-kind-${entry.$1 ?? 'all'}'),
                label: entry.$2,
                selected: _shelfKindFilter == entry.$1,
                palette: palette,
                onTap: () => setState(() => _shelfKindFilter = entry.$1),
              ),
            ],
          ],
        ),
      );
    }
    return ShelfKindFilter(
      selected: _shelfKindFilter,
      onChanged: (value) => setState(() => _shelfKindFilter = value),
    );
  }

  /// Custom groups as horizontal chips. Selecting a chip is the same
  /// [ShelfViewStore] category update as choosing from the group sheet.
  Widget _classicGroupChips(HomePalette palette, {required int tab}) {
    final store = ShelfGroupStore.instance;
    final category = _categoryForTab(tab);
    final counts = <String, int>{};
    var unfiledCount = 0;
    var total = 0;
    if (tab == 0) {
      for (final entry in _shelf) {
        if (!DramaFeaturePreferences.allowsKind(entry.item.kind)) continue;
        total++;
        final group = store.groupOfKey(entry.contentKey);
        if (group == ShelfCategory.unfiled) {
          unfiledCount++;
        } else {
          counts[group] = (counts[group] ?? 0) + 1;
        }
      }
    }
    final chips = <Widget>[
      _ClassicGroupChip(
        key: const Key('shelf-group-tab-_all'),
        label: '全部',
        count: tab == 0 ? total : null,
        active: category == ShelfCategory.all,
        palette: palette,
        onTap: () => unawaited(_selectCategory(ShelfCategory.all)),
      ),
      for (final entry in store.groups.entries)
        _ClassicGroupChip(
          key: Key('shelf-group-tab-${entry.key}'),
          label: entry.value,
          count: tab == 0 ? (counts[entry.key] ?? 0) : null,
          active: category == entry.key,
          palette: palette,
          onTap: () => unawaited(_selectCategory(entry.key)),
        ),
      _ClassicGroupChip(
        key: const Key('shelf-group-tab-_unfiled'),
        label: '未分组',
        count: tab == 0 ? unfiledCount : null,
        active: category == ShelfCategory.unfiled,
        palette: palette,
        onTap: () => unawaited(_selectCategory(ShelfCategory.unfiled)),
      ),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (index, chip) in chips.indexed) ...[
            if (index > 0) const SizedBox(width: 6),
            chip,
          ],
        ],
      ),
    );
  }

  /// Inline filter card shared by A/B/C. Each style passes only the sections
  /// that its arrangement exposes; the controls themselves are identical.
  Widget _classicFilterPanel(
    HomePalette palette, {
    required bool showKinds,
    required bool showToday,
  }) {
    final view = ShelfViewStore.instance;
    final state = view.state;
    final hasChanges =
        state.sort != ShelfSort.recentRead ||
        state.filter != ShelfReadingFilter.all ||
        state.source != ShelfSourceFilter.all ||
        _shelfKindFilter != null;
    Widget section(String title, Widget child, {Widget? trailing}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            ),
            ?trailing,
          ],
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
    Widget choice<T>(
      T value,
      T current,
      String label,
      ValueChanged<T> onChanged,
    ) => _ClassicFilterChoice(
      label: label,
      selected: current == value,
      palette: palette,
      onTap: () => onChanged(value),
    );
    final panel = Container(
      key: const Key('classic-shelf-filter-panel'),
      margin: const EdgeInsets.fromLTRB(
        ShelfTokens.screenPadding,
        4,
        ShelfTokens.screenPadding,
        2,
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: palette.eink
              ? palette.line
              : palette.line.withValues(alpha: .7),
          width: palette.eink ? 1 : .6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showKinds) ...[
            section('内容类型', _classicKindSelector(palette)),
            const SizedBox(height: 10),
          ],
          section(
            '阅读状态',
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (value, label) in const [
                  (ShelfReadingFilter.all, '全部'),
                  (ShelfReadingFilter.unread, '未读'),
                  (ShelfReadingFilter.reading, '阅读中'),
                  (ShelfReadingFilter.finished, '已读完'),
                ])
                  choice(value, state.filter, label, (v) {
                    unawaited(
                      _persist(() => view.setFilter(v), message: '筛选已更新，但未能保存'),
                    );
                  }),
              ],
            ),
            trailing: hasChanges
                ? TextButton(
                    key: const Key('classic-shelf-filter-reset'),
                    onPressed: _resetClassicFilters,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: HomePalette.accentOf(context),
                    ),
                    child: const Text(
                      '重置',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 10),
          section(
            '排序方式',
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (value, label) in const [
                  (ShelfSort.recentRead, '最近阅读'),
                  (ShelfSort.recentAdded, '最近加入'),
                  (ShelfSort.title, '书名'),
                ])
                  choice(value, state.sort, label, (v) {
                    unawaited(
                      _persist(() => view.setSort(v), message: '排序已更新，但未能保存'),
                    );
                  }),
              ],
            ),
            trailing: showToday ? _classicTodayText(palette) : null,
          ),
          const SizedBox(height: 10),
          section(
            '书籍来源',
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (value, label, enabled) in [
                  (ShelfSourceFilter.all, '全部', true),
                  (ShelfSourceFilter.local, '本地导入', true),
                  (ShelfSourceFilter.cached, '已缓存', _cacheScanComplete),
                  (ShelfSourceFilter.online, '在线收藏', true),
                ])
                  Opacity(
                    opacity: enabled ? 1 : .45,
                    child: IgnorePointer(
                      ignoring: !enabled,
                      child: choice(value, state.source, label, (v) {
                        unawaited(
                          _persist(
                            () => view.setSource(v),
                            message: '来源已更新，但未能保存',
                          ),
                        );
                      }),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return panel;
  }

  void _setClassicLayout(BookshelfLayout layout) {
    unawaited(
      _persist(() => _classicLayout.setLayout(layout), message: '布局已更新，但未能保存'),
    );
  }

  Widget _classicTabRow(HomePalette palette) => Padding(
    // 页头收缩（issue #478）：上 12 → 6、下 7 → 4。一级 tab 与状态栏、
    // 工具条各自留 6/4 的呼吸，仍看得出层级，但比原来少占 9dp，
    // 这 9dp 直接变成了书封宫格的高度。
    padding: const EdgeInsets.only(
      top: 6,
      bottom: 4,
      left: ShelfTokens.screenPadding,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          // The normal-size geometry is the old row; large accessibility text
          // can scroll the tabs without pushing search/more off screen.
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Stack(
              children: [
                Row(
                  key: const Key('library-tabs'),
                  children: [
                    for (var index = 0; index < _tabTitles.length; index++) ...[
                      if (index > 0) SizedBox(width: _classicTabGap),
                      _ClassicTabButton(
                        key: _classicTabKeys[index],
                        label: _tabTitles[index],
                        selected: _tab == index,
                        palette: palette,
                        width: _classicTabWidth(index),
                        onTap: () => _selectTab(index),
                      ),
                    ],
                  ],
                ),
                // The underline is drawn once for the row, so it slides
                // between the tabs while a finger is down. It listens to the
                // swipe progress, so it follows the finger frame by frame.
                ValueListenableBuilder<double>(
                  valueListenable: _tabProgress,
                  builder: (context, progress, _) {
                    final position = _classicFloatingPosition(progress);
                    final indicatorWidth = _classicIndicatorWidth(position);
                    final left = _classicUnderlineLeftForPosition(
                      position,
                      indicatorWidth,
                    );
                    if (left == null) return const SizedBox.shrink();
                    // While a finger is down the underline tracks the content
                    // exactly; an implicit animation here would lag behind the
                    // gesture and then visibly catch up (a hop) at the end.
                    return AnimatedPositioned(
                      key: const Key('classic-tab-underline'),
                      left: left,
                      bottom: 0,
                      width: indicatorWidth,
                      height: 3,
                      duration: progress == 0
                          ? _classicUnderlineDuration
                          : Duration.zero,
                      curve: Curves.easeOutCubic,
                      child: Container(
                        decoration: BoxDecoration(
                          color: palette.isMinimal
                              ? palette.ink
                              : HomePalette.accentOf(context),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        _classicHeaderActions(palette),
      ],
    ),
  );

  void _handleClassicMenu(_ClassicMenuAction action) {
    final layout = action.layout;
    if (layout != null) {
      _setClassicLayout(layout);
      return;
    }
    switch (action) {
      case _ClassicMenuAction.importBook:
        unawaited(_importLocalBook());
      case _ClassicMenuAction.cachedBooks:
        _openCachedBooks();
      case _ClassicMenuAction.filter:
        unawaited(_openFilterSheet());
      case _ClassicMenuAction.categories:
        unawaited(_openCategorySheet());
      case _ClassicMenuAction.clearFilters:
        unawaited(_clearFilters());
      case _ClassicMenuAction.edit:
        _enterEdit();
      case _ClassicMenuAction.clearHistory:
        unawaited(_confirmClear());
      case _ClassicMenuAction.switchGrid:
      case _ClassicMenuAction.switchDouble:
      case _ClassicMenuAction.switchList:
        break;
    }
  }

  Widget _classicToolbar(HomePalette palette, int tab) =>
      switch (_classicHeaderStyle) {
        ClassicShelfHeaderStyle.minimal => _classicMinimalToolbar(palette, tab),
        ClassicShelfHeaderStyle.channel => _classicChannelToolbar(palette, tab),
        ClassicShelfHeaderStyle.pills => _classicPillsToolbar(palette, tab),
      };

  /// A · Two rows: top tabs + two icon actions; one compact toolbar row with
  /// group, filters, in-shelf search and layout. Type chips live in the
  /// collapsible inline filter card. A deliberately omits the today-reading
  /// text both in the row and in the filter card.
  Widget _classicMinimalToolbar(HomePalette palette, int tab) {
    final search = _buildShelfSearchBar(tab);
    final panel = _classicFilterPanelOpen;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ShelfTokens.screenPadding,
        2,
        ShelfTokens.screenPadding,
        6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tab == 0)
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _classicHeaderGroupTrigger(palette, tab: tab),
                        const SizedBox(width: 6),
                        _classicFilterToggle(palette),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                _classicInSearchToggle(palette),
                _classicLayoutControl(palette),
              ],
            )
          else
            Row(
              children: [
                Expanded(child: _classicCollectionFilters(palette)),
                const SizedBox(width: 4),
                _classicLayoutControl(palette),
              ],
            ),
          if (panel)
            _classicFilterPanel(palette, showKinds: tab == 0, showToday: false),
          search,
        ],
      ),
    );
  }

  /// B · Three rows: top tabs + three icon actions; a plain-text channel row
  /// with layout; then groups + today + filters.
  Widget _classicChannelToolbar(HomePalette palette, int tab) {
    final search = _buildShelfSearchBar(tab);
    final panel = _classicFilterPanelOpen;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              left: ShelfTokens.screenPadding,
              right: 8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: tab == 0
                      ? _classicKindSelector(palette, plain: true)
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: _classicCollectionFilters(palette),
                        ),
                ),
                Container(
                  width: 1,
                  height: 18,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: palette.line,
                ),
                _classicLayoutControl(palette),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ShelfTokens.screenPadding,
              4,
              ShelfTokens.screenPadding,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: tab == 0
                      ? (_classicHasCustomGroups
                            ? _classicGroupChips(palette, tab: tab)
                            : Align(
                                alignment: Alignment.centerLeft,
                                child: _classicHeaderGroupTrigger(
                                  palette,
                                  tab: tab,
                                ),
                              ))
                      : _classicHeaderGroupTrigger(palette, tab: tab),
                ),
                const SizedBox(width: 6),
                if (tab == 0) ...[
                  _classicTodayText(palette, short: true),
                  const SizedBox(width: 6),
                ],
                _classicFilterToggle(palette, showCount: false),
              ],
            ),
          ),
          if (panel)
            _classicFilterPanel(
              palette,
              showKinds: false,
              showToday: _todayMinutes > 0,
            ),
          search,
        ],
      ),
    );
  }

  /// C · Two rows by default: top tabs + three icon actions; capsule type
  /// strip with group / filter / layout icons. The group chip row is shown
  /// only when custom groups exist or a group is selected.
  Widget _classicPillsToolbar(HomePalette palette, int tab) {
    final search = _buildShelfSearchBar(tab);
    final panel = _classicFilterPanelOpen;
    final showGroups =
        tab == 0 &&
        (_classicHasCustomGroups || _categoryForTab(tab) != ShelfCategory.all);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              left: ShelfTokens.screenPadding,
              right: 8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: tab == 0
                      ? _classicKindSelector(palette, pills: true)
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: _classicCollectionFilters(palette),
                        ),
                ),
                const SizedBox(width: 2),
                if (tab == 0) _classicGroupIconAction(palette),
                _classicFilterIconToggle(palette),
                _classicLayoutControl(palette),
              ],
            ),
          ),
          if (showGroups)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ShelfTokens.screenPadding,
                4,
                ShelfTokens.screenPadding,
                0,
              ),
              child: Row(
                children: [
                  Expanded(child: _classicGroupChips(palette, tab: tab)),
                ],
              ),
            ),
          if (panel)
            _classicFilterPanel(
              palette,
              showKinds: false,
              showToday: _todayMinutes > 0,
            ),
          search,
        ],
      ),
    );
  }
}

class _ClassicKindTab extends StatelessWidget {
  const _ClassicKindTab({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? palette.ink : palette.muted,
                ),
              ),
              const SizedBox(height: 4),
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: selected ? 14 : 0,
                height: 2.5,
                decoration: BoxDecoration(
                  color: palette.isMinimal
                      ? palette.ink
                      : HomePalette.accentOf(context),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ClassicKindPill extends StatelessWidget {
  const _ClassicKindPill({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.selectedBg,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final HomePalette palette;
  final Color selectedBg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = HomePalette.accentOf(context);
    return Semantics(
      button: true,
      selected: selected,
      child: TextButton(
        onPressed: onTap,
        clipBehavior: Clip.antiAlias,
        style: TextButton.styleFrom(
          backgroundColor: selected ? selectedBg : palette.soft,
          foregroundColor: selected
              ? (palette.eink ? palette.canvas : accent)
              : palette.ink,
          minimumSize: const Size(40, 30),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.compact,
          shape: const StadiumBorder(),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _ClassicFilterChoice extends StatelessWidget {
  const _ClassicFilterChoice({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = HomePalette.accentOf(context);
    return Semantics(
      button: true,
      selected: selected,
      child: TextButton(
        onPressed: onTap,
        clipBehavior: Clip.antiAlias,
        style: TextButton.styleFrom(
          backgroundColor: selected
              ? (palette.eink ? palette.ink : palette.surface)
              : palette.surface.withValues(alpha: palette.dark ? .35 : .65),
          foregroundColor: selected
              ? (palette.eink ? palette.canvas : accent)
              : palette.ink,
          minimumSize: const Size(44, 32),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
            side: palette.eink
                ? BorderSide(color: palette.line)
                : selected
                ? BorderSide(color: accent.withValues(alpha: .45))
                : BorderSide.none,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
