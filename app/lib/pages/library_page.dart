import '../widgets/app_popup_menu.dart';
import '../services/drama_feature_preferences.dart';
import '../widgets/tablet_layout.dart';
import '../widgets/theme_backdrop.dart';

import 'dart:async';

import 'package:flutter/cupertino.dart';

import '../services/sync/multi_device_sync_service.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/media_item.dart';
import '../models/shelf_categories.dart';
import '../models/shelf_identity.dart';
import '../models/shelf_view_state.dart';
import '../models/shuqi_book.dart';
import '../services/app_log.dart';
import '../services/app_style_tokens.dart';
import '../services/app_theme.dart';
import '../services/theme_package.dart';
import '../services/book_open_preferences.dart';
import '../services/book_export_service.dart';
import '../services/book_updates.dart';
import '../services/cover_url_expiry.dart';
import '../services/chapter_cache_store.dart';
import '../services/cached_library.dart';
import '../services/shell_visibility.dart';
import '../services/classic_shelf_layout.dart';
import '../services/classic_shelf_header_preferences.dart';
import '../services/connectivity_status.dart';
import '../services/desktop_platform.dart';
import '../services/imported_book_store.dart';
import '../services/last_read_launcher.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/platform_capabilities.dart';
import '../services/haptic_preferences.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/plugin_manager.dart';
import '../services/reading_progress.dart';
import '../services/rss_reader_bridge.dart';
import '../services/shelf_group_store.dart';
import '../services/shelf_projection.dart';
import '../services/shelf_store.dart';
import '../services/shelf_view_store.dart';
import '../services/txt_text_pipeline.dart';
import '../services/update_check_gate.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/bookshelf_card.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/home/home_chip.dart';
import '../widgets/home/home_design.dart';
import '../widgets/root_back_coordinator.dart';
import '../widgets/shelf/book_collection_tiles.dart';
import '../widgets/shelf/shelf_book_edit_sheet.dart';
import '../widgets/shelf/shelf_collection_view.dart';
import '../widgets/shelf/shelf_design.dart';
import '../widgets/shelf/shelf_empty.dart';
import '../widgets/shelf/shelf_group_strip.dart';
import '../widgets/shelf/shelf_groups_sheet.dart';
import '../widgets/shelf/shelf_kind_filter.dart';
import '../widgets/shelf/shelf_performance_scope.dart';
import '../widgets/wenku/src/performance_preferences.dart';
import '../widgets/shelf/shelf_search_bar.dart';
import '../widgets/tab_swipe_area.dart';
import '../widgets/sliding_tab_indicator.dart';
import 'plugin_source_pages.dart';
import '../widgets/wenku/archive_shelf.dart';
import '../widgets/wenku/book_collection_layout.dart';
import '../widgets/wenku/shelf_options_sheet.dart';
import '../widgets/wenku/shelf_toolbar.dart';
import '../widgets/wenku/src/app_text.dart';
import '../widgets/wenku/src/archive_shelf_entry.dart';
import '../widgets/wenku/src/dock_layout.dart';
import '../widgets/wenku/wenku_archive.dart';
import '../widgets/wenku/wenku_feature.dart';
import '../widgets/wenku/wenku_glass.dart';
import '../widgets/wenku/wenku_loading.dart';
import '../widgets/wenku/wenku_overlay.dart';
import '../widgets/wenku/wenku_reveal.dart';
import '../widgets/wenku/wenku_segments.dart';
import 'cached_book_reader.dart';
import 'library_cached_view.dart';
import 'detail_page.dart';
import 'txt_toc_rules_page.dart';

part 'library_classic_chrome.dart';
part 'library_classic_header.dart';
part 'library_classic_views.dart';
part 'library_classic_widgets.dart';
part 'library_page_actions.dart';
part 'library_shelf_chrome.dart';
part 'library_shelf_entry.dart';
part 'library_shelf_views.dart';
part 'library_shelf_widgets.dart';

/// 顶栏一级 tab 的官方文案（amg.xml 的 SlidingTabLayout；顺序同官方
/// 书架页：书架 / 历史 / 收藏）。官方还有「圈子」，本地无此功能不设。

/// 经典主题 tab 下划线在两个标签之间滑动所需的时间。它比文字动画长，因为
/// 下划线要走过一段看得见的距离。
const _classicUnderlineDuration = Duration(milliseconds: 300);

/// 官方分工：书架 tab 只放书籍类，追剧 / 追漫的视频类只进「收藏」tab
/// （与短剧页收藏频道同一批 [ShelfStore] 数据）。
bool _isVideoKind(String kind) => kind == 'video' || kind == 'manju';

/// 「更多」菜单只保留 fqapp 有数据源的入口。版式已移进视图弹层
/// （design §1.3 #10），菜单不再承载 switchGrid/switchDouble/switchList。
enum _MenuAction {
  importBook('导入图书', CupertinoIcons.arrow_down_doc),
  cachedBooks('离线缓存', CupertinoIcons.tray_arrow_down),
  clearHistory('清空历史', CupertinoIcons.trash);

  const _MenuAction(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// 书架页：同一份状态下切换档案书架与旧版经典书架（三 tab）。
///
/// 经典版式由 [ClassicShelfLayout] 独立持久化，使用原三档卡片与页头；
/// 档案版式、排序、阅读状态、来源、分类、宫格密度与立体书架参数来自
/// [ShelfViewStore]；分组来自 [ShelfGroupStore]；排序/筛选由
/// [ShelfProjection] 完成。视觉按上游 1:1（WenkuPage / ShelfToolbar /
/// ArchiveFileCarousel / ShelfNovelRow / ShelfBookGridTile / showJellySheet /
/// GlassMenuAnchor），fqapp 专有行为（长按编辑、多选移出与撤销、历史删除
/// 确认、续读分流、离线直读、更新检测、本地导入、下拉刷新、编辑态拦截返回、
/// 隐藏 tab 不重建）全部保留。
/// 一次批量更新探测覆盖的书数：官方 `bookapi/multi-detail` 的单批上限。
const int _updateProbeBatchSize = 100;

class LibraryPage extends StatefulWidget {
  /// 空书架上的「去书城找书」要切到首页 tab；由 RootShell 注入，测试里可以为
  /// 空，此时按钮不响应。
  final VoidCallback? onBrowse;
  final ValueChanged<bool>? onEditingChanged;

  /// 收藏 tab 空态上的「找短剧」要切到短剧 tab；由 RootShell 注入，测试里
  /// 可以为空，此时按钮不响应。
  final VoidCallback? onFindDrama;

  /// 离线直读要用的三件外部依赖；都缺省走真实实现，注入后测试可完全离线
  /// （与缓存页、详情页的注入同一套路）。
  final ChapterCache? cacheStore;
  final CachedLibrary? cachedLibrary;
  final ReaderStore? readerStore;
  final Future<ConnectivityView> Function()? connectivity;
  final BookDirectoryLoader? directoryLoader;
  final BookChapterCountLoader? chapterCountLoader;
  final BookUpdateBatchLoader? updateBatchLoader;
  final BookUpdateSnapshotLoader? updateSnapshotLoader;

  /// 后台检查目录更新的最短间隔；下拉刷新总是强制检查。测试可传
  /// [Duration.zero]，让每次可见 / 回前台都真正重查。
  final Duration updateCheckInterval;

  /// 本页在壳层里的下标，用来判断 [shellVisibleTab] 是否指向自己。
  ///
  /// 独立页面/测试把它设成宿主的下标即可；默认按主壳层的顺序取 2。
  final int shellIndex;

  /// Optional cache-miss counter for focused large-shelf widget tests.
  @visibleForTesting
  final ValueNotifier<int>? debugVisibleProjectionBuildCount;

  /// Optional lightweight reader target for widget tests verifying shelf
  /// cached-resume routing without mounting the full [ReaderPage] I/O stack.
  @visibleForTesting
  final RecentBookReaderBuilder? debugRecentReaderBuilder;

  const LibraryPage({
    super.key,
    this.onBrowse,
    this.onEditingChanged,
    this.onFindDrama,
    this.cacheStore,
    this.cachedLibrary,
    this.readerStore,
    this.connectivity,
    this.directoryLoader,
    this.chapterCountLoader,
    this.updateBatchLoader,
    this.updateSnapshotLoader,
    this.updateCheckInterval = const Duration(minutes: 10),
    this.shellIndex = 2,
    this.debugVisibleProjectionBuildCount,
    this.debugRecentReaderBuilder,
  });

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

/// 书架页状态的共享字段与生命周期。拆出去的动作 / 页头 / 内容区 mixin
/// （library_page_actions.dart、library_shelf_chrome.dart、
/// library_shelf_views.dart）都 `on` 这个 mixin，从而共用同一份状态。
mixin _LibraryPageStateBase on State<LibraryPage>, WidgetsBindingObserver {
  List<String> get _tabTitles => DramaFeaturePreferences.visible
      ? const ['书架', '浏览历史', '收藏', '已缓存']
      : const ['书架', '浏览历史', '已缓存'];

  int get _cachedTabIndex => _tabTitles.length - 1;
  late final CachedLibrary _cachedLibrary =
      widget.cachedLibrary ??
      CachedLibrary(
        novels: widget.cacheStore is ChapterCacheStore
            ? widget.cacheStore as ChapterCacheStore
            : null,
      );

  Widget _cachedView() => LibraryCachedView(
    key: const ValueKey('library-cached-view'),
    library: _cachedLibrary,
    active: _tab == _cachedTabIndex,
    readerStore: widget.readerStore,
    onBrowse: widget.onBrowse,
    emptyBuilder: AppStyleTokens.of(context).isClassic
        ? (_) => _ClassicEmptyNotice(
            icon: LucideIcons.book_open,
            title: '暂无已缓存内容',
            message: '去书城发现故事，缓存后可离线阅读或收听',
            actionLabel: '去书城找书',
            actionKey: const Key('cached-browse-button'),
            onAction: widget.onBrowse,
          )
        : null,
  );

  /// The anchors of the classic tab buttons, used to place the underline.
  List<GlobalKey> _classicTabKeys = const [];

  /// The measured centres of the classic tabs.
  List<double> _classicTabCentres = const [];
  List<double> _classicTabWidths = const [];

  double get _classicTabGap => _tabTitles.length > 3 ? 2 : 10;

  /// The reserved width of every classic tab.
  ///
  /// Every tab is measured with the *selected* typography (16sp), so the row
  /// keeps the same geometry whichever tab is active. Measuring with the
  /// live typography would make the active tab wider and shift every tab
  /// after it - the row would jump on every swipe.
  double _classicTabWidth(int index) {
    if (index < 0 || index >= _tabTitles.length) return 0;
    final painter = TextPainter(
      text: TextSpan(
        text: _tabTitles[index],
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -.3,
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    // 2dp of padding on each side.
    final width = painter.width + 2;
    painter.dispose();
    return width;
  }

  /// Rebuild the anchors when the tab count changes.
  void _syncClassicTabKeys() {
    if (_classicTabKeys.length == _tabTitles.length) return;
    _classicTabKeys = [
      for (var index = 0; index < _tabTitles.length; index++) GlobalKey(),
    ];
  }

  /// Measure the tabs once the layout is done.
  void _scheduleClassicMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _measureClassicTabs();
    });
  }

  /// Measure the classic tab buttons so the underline can sit on them.
  ///
  /// 宽度只跟文案 + 字体缩放有关，缓存下来：下划线宽度在横滑期间是逐帧
  /// 求值的，每次重排全部 `TextPainter` 等于每帧做几次文本布局。
  ///
  /// 测量结果变了要 `setState`：标签按**实时**字号排版、下划线读的是这份
  /// 缓存，只写字段不重建会让系统字号变化后两者一直错位（直到用户再点一次
  /// 标签才自愈）。
  void _measureClassicTabs() {
    final widths = <double>[
      for (var index = 0; index < _tabTitles.length; index++)
        _classicTabWidth(index),
    ];
    if (widths.length != _tabTitles.length) return;
    final changed = !listEquals(widths, _classicTabWidths);
    _classicTabWidths = widths;
    _classicTabCentres = SlidingTabStrip.centres(widths, gap: _classicTabGap);
    if (changed && mounted) setState(() {});
  }

  /// The width of the classic tab underline, centred on each tab.
  ///
  /// 26dp is the width the old per-tab underline used; it stays the floor so
  /// two-character labels look unchanged, and longer labels ("浏览历史") grow
  /// up to 40dp instead of being clipped at the old fixed 26.
  static const double _classicIndicatorMinWidth = 26;
  static const double _classicIndicatorMaxWidth = 40;

  /// The underline width at the floating [position].
  ///
  /// Scales with the reserved tab widths so long labels (e.g. "浏览历史")
  /// get a proportionally longer underline.
  double _classicIndicatorWidth(double position) {
    if (_tabTitles.isEmpty) return _classicIndicatorMinWidth;
    // 测量结果由 [_measureClassicTabs] 缓存；还没测过时退回现算一次。
    final widths = _classicTabWidths.length == _tabTitles.length
        ? _classicTabWidths
        : <double>[
            for (var index = 0; index < _tabTitles.length; index++)
              _classicTabWidth(index),
          ];
    return SlidingTabStrip.indicatorWidth(
      widths: widths,
      position: position,
      ratio: 0.5,
      min: _classicIndicatorMinWidth,
      max: _classicIndicatorMaxWidth,
    );
  }

  /// The floating tab position (selected + progress, fractional).
  double _classicFloatingPosition(double progress) => SlidingTabStrip.position(
    index: _tab,
    progress: progress,
    count: _tabTitles.length,
  );

  /// The underline's x (left edge) at the floating [position].
  ///
  /// Delegates to [SlidingTabStrip] for the shared position→left-edge math.
  /// [indicatorWidth] is the full width of the underline bar.
  double? _classicUnderlineLeftForPosition(
    double position,
    double indicatorWidth,
  ) {
    if (_classicTabCentres.isEmpty || _tabTitles.length <= 1) return null;
    return SlidingTabStrip.indicatorLeft(
      centres: _classicTabCentres,
      position: position,
      indicatorWidth: indicatorWidth,
    );
  }

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  int _tab = 0;

  /// The live horizontal swipe progress, handed from the swipe area to the
  /// classic tab row so the underline follows the finger.
  ///
  /// A notifier rather than a plain field: the row is rebuilt on every frame
  /// of the drag, and rebuilding the whole shelf page for that would drop
  /// its scroll positions and the edit selection.
  final ValueNotifier<double> _tabProgress = ValueNotifier<double>(0);
  bool _editing = false;

  void _setEditing(bool editing) {
    if (_editing == editing) return;
    _editing = editing;
    widget.onEditingChanged?.call(editing);
  }

  bool _importingBook = false;
  bool _assigningCategory = false;
  final Set<String> _selected = {};
  int _todayMinutes = 0;
  List<_ShelfEntry> _shelf = const [];
  List<_ShelfEntry> _browseHistory = const [];
  List<_ShelfEntry> _collection = const [];
  List<ShelfRecord> _shelfRecordSnapshot = const [];
  List<ShelfRecord> _collectionRecordSnapshot = const [];

  /// 收藏 tab 的类型筛选：null 全部 / video 短剧 / manju 漫剧（官方还有
  /// 「其他视频」，本地没有这种 kind，不放空壳胶囊）。
  String? _collectionFilter;

  /// 书架 tab 的媒介类型筛选:null 全部 / book 小说 / manga 漫画 /
  /// video 短剧 / manju 漫剧 / audio 听书。书架 tab 收全部条目,
  /// 「收藏」tab 仍是视频源的独立视图。
  String? _shelfKindFilter;
  bool _shelfSearchOpen = false;
  bool _classicFilterExpanded = false;
  String _shelfSearchQuery = '';
  final TextEditingController _shelfSearchController = TextEditingController();
  final FocusNode _shelfSearchFocusNode = FocusNode();
  bool _visible = false;
  bool _routeVisible = true;
  final Map<String, int> _latestChapterCounts = {};
  final _updateChecks = UpdateCheckGate();

  /// 离线缓存扫描结果（源限定键，如 `book:123`）。扫描完成前「已缓存」
  /// 来源筛选不匹配任何行，页面显示「正在检查离线缓存…」；扫描失败时
  /// 保持未完成并显示「离线缓存暂不可用」。
  Set<String> _cachedContentKeys = const {};
  bool _cacheScanComplete = false;
  bool _cacheScanFailed = false;
  Future<void>? _cacheScan;
  int _cacheScanRevision = 0;

  /// Keep the sorted history and its identity index until Hive changes. View
  /// preferences and cache scans only need to rebuild the shelf projection.
  List<Map<String, dynamic>>? _historySnapshot;
  Map<String, Map<String, dynamic>> _historyByIdentity = const {};
  bool _shelfDirty = true;
  bool _collectionDirty = true;
  bool _shelfRecordsDirty = true;
  bool _presentationDirty = false;
  bool _todayMinutesDirty = true;
  bool _dataReloadScheduled = false;
  bool _cacheScanScheduled = false;
  bool _updateRefreshScheduled = false;
  int _shelfProjectionBuildCount = 0;
  int _shelfEntriesRevision = 0;
  int _collectionEntriesRevision = 0;
  int _historyEntriesRevision = 0;
  final Map<int, _VisibleEntriesCache> _visibleEntriesCache = {};
  bool _openingBook = false;

  @visibleForTesting
  int get debugShelfProjectionBuildCount => _shelfProjectionBuildCount;

  void _invalidateVisibleEntries([int? tab]) {
    if (tab == null) {
      _visibleEntriesCache.clear();
    } else {
      _visibleEntriesCache.remove(tab);
    }
  }

  /// 立体书架只在首次出现时播放入场；切 tab / 隐藏后回来不重播。
  bool _carouselEntrancePlayed = false;

  /// 最近一次宫格几何，供视图弹层的密度预览使用。
  BookGridViewport? _gridViewport;

  late final Listenable _historyChanges;
  late final Listenable _readTimeChanges;
  late final ValueListenable<int> _shelfChanges;
  late final Listenable _viewChanges;
  late final ClassicShelfLayout _classicLayout;
  late final ValueListenable<int> _groupChanges;

  /// 立体书架宽屏信息栏的按钮文案取决于「书架点书直达阅读器」偏好。
  /// 页面必须在冷启动时加载它并跟随变化，否则用户关掉开关后仍显示
  /// 「继续阅读 / 开始阅读」（design §2.5：传实际值）。
  late final ValueNotifier<bool> _shelfDirectReader;
  RootBackCoordinatorController? _backCoordinator;

  bool _editBackBlocker() => _visible && _editing;

  @override
  void initState() {
    super.initState();
    DramaFeaturePreferences.visibility.addListener(_onDramaChanged);
    WidgetsBinding.instance.addObserver(this);
    shellVisibleTab.addListener(_onShellVisibility);
    _syncClassicTabKeys();
    _scheduleClassicMeasure();
    _historyChanges = LibraryStore.instance.historyListenable
      ..addListener(_historyChanged);
    _readTimeChanges = LibraryStore.instance.readTimeListenable
      ..addListener(_readTimeChanged);
    _shelfChanges = ShelfStore.instance.listenable..addListener(_shelfChanged);
    _viewChanges = ShelfViewStore.instance..addListener(_presentationChanged);
    _classicLayout = ClassicShelfLayout.instance
      ..addListener(_presentationChanged);
    unawaited(_classicLayout.load());
    ClassicShelfHeaderPreferences.instance.addListener(_presentationChanged);
    unawaited(ClassicShelfHeaderPreferences.instance.load());
    _groupChanges = ShelfGroupStore.instance.listenable
      ..addListener(_presentationChanged);
    _shelfDirectReader = BookOpenPreferences.instance.shelfDirectReader
      ..addListener(_presentationChanged);
    unawaited(BookOpenPreferences.instance.load());
    unawaited(_loadViewPreferences());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final coordinator = RootBackCoordinator.maybeOf(context);
    if (!identical(_backCoordinator, coordinator)) {
      _backCoordinator?.removeBlocker(_editBackBlocker);
      _backCoordinator = coordinator;
      _backCoordinator?.addBlocker(_editBackBlocker);
    }
    // 可见性由壳层的 [shellVisibleTab] 通知，不再读 `TickerMode`：后者会让
    // 整页在每次底部切页时 `didChangeDependencies` → 重建。
    _routeVisible = ModalRoute.isCurrentOf(context) ?? true;
    final shown = shellVisibleTab.value;
    _applyVisibility(
      _routeVisible && (shown == null || shown == widget.shellIndex),
    );
    // 字号（textScaler）与方向变了要重新量标签：按钮按实时字号排版，
    // 下划线读的是这份测量缓存，不重量就会一直错位。
    _scheduleClassicMeasure();
  }

  /// 壳层切走/切回：只补数据与刷新，不触发整页重建。
  void _onShellVisibility() {
    if (!mounted) return;
    final shown = shellVisibleTab.value;
    _applyVisibility(
      _routeVisible && (shown == null || shown == widget.shellIndex),
    );
  }

  void _applyVisibility(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    // Catch up once when returning from another tab or an opaque route.
    // Skip rebuilding 5000+ shelf entries if nothing changed while hidden so
    // tab switches stay instant and preserve scroll/cover state without jank.
    if (visible) {
      if (_shelfDirty ||
          _collectionDirty ||
          _shelfRecordsDirty ||
          _historySnapshot == null) {
        _load();
      } else if (_presentationDirty || _todayMinutesDirty) {
        _refreshDeferredPresentation();
      }
      _scheduleUpdateRefresh();
      if (!_cacheScanComplete) _scheduleCacheScan();
    }
  }

  /// Retained pages stay off the rebuild path while hidden: a write only marks
  /// them dirty and the snapshot is reloaded on the next visit.
  void _onDramaChanged() {
    final wasCached = _tab == _classicTabKeys.length - 1;
    if (!DramaFeaturePreferences.visible) {
      if (_tab == 2) _tab = 0;
      if (!DramaFeaturePreferences.allowsKind(_shelfKindFilter)) {
        _shelfKindFilter = null;
      }
      _collectionFilter = null;
      _setEditing(false);
      _selected.clear();
      _tabProgress.value = 0;
    }
    if (wasCached) _tab = _cachedTabIndex;
    _syncClassicTabKeys();
    _scheduleClassicMeasure();
    _presentationChanged();
  }

  void _shelfChanged() {
    _shelfRecordsDirty = true;
    _scheduleDataReload();
  }

  void _historyChanged() {
    _historySnapshot = null;
    _shelfDirty = true;
    _collectionDirty = true;
    _scheduleDataReload();
  }

  /// Hive emits an event for every imported key, even for putAll. Fold those
  /// events into one snapshot per frame instead of projecting 5000 rows 5000
  /// times while an import page covers the retained shelf.
  void _scheduleDataReload() {
    if (!mounted || !_visible || _dataReloadScheduled) return;
    _dataReloadScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _dataReloadScheduled = false;
      if (mounted && _visible) _load();
    });
    binding.ensureVisualUpdate();
  }

  void _presentationChanged() {
    _presentationDirty = true;
    if (!_visible || !mounted) return;
    _presentationDirty = false;
    setState(() {});
  }

  void _refreshDeferredPresentation() {
    final minutes = _todayMinutesDirty ? _todayReadMinutes() : _todayMinutes;
    final minutesChanged = minutes != _todayMinutes;
    final presentationChanged = _presentationDirty;
    _todayMinutes = minutes;
    _todayMinutesDirty = false;
    _presentationDirty = false;
    if (minutesChanged || presentationChanged) {
      setState(() {});
    }
  }

  void _readTimeChanged() {
    _todayMinutesDirty = true;
    if (!_visible) return;
    final minutes = _todayReadMinutes();
    _todayMinutesDirty = false;
    if (_todayMinutes != minutes) setState(() => _todayMinutes = minutes);
  }

  Future<void> _loadViewPreferences() async {
    try {
      await ShelfViewStore.instance.load();
    } catch (_) {
      // ShelfViewStore.load keeps defaults and marks itself loaded.
    }
    _presentationChanged();
  }

  void _scheduleCacheScan() {
    if (!mounted ||
        !_visible ||
        _cacheScanComplete ||
        _cacheScan != null ||
        _cacheScanScheduled) {
      return;
    }
    _cacheScanScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _cacheScanScheduled = false;
      if (mounted && _visible && !_cacheScanComplete) unawaited(_scanCache());
    });
    binding.ensureVisualUpdate();
  }

  /// Wait for transition frames without polling the event loop. An idle
  /// scheduler task retries with zero-delay timers while animations run,
  /// which can spin forever when a widget test advances its fake clock.
  /// Bound the frame wait so a persistent animation cannot starve the
  /// background update sweep.
  void _afterTransition(VoidCallback callback) {
    var frames = 0;
    final binding = WidgetsBinding.instance;
    void afterFrame(Duration _) {
      if (mounted &&
          _visible &&
          binding.transientCallbackCount > 0 &&
          frames++ < 30) {
        binding.addPostFrameCallback(afterFrame);
        return;
      }
      callback();
    }

    binding.addPostFrameCallback(afterFrame);
    binding.ensureVisualUpdate();
  }

  /// 一次扫描得到「已缓存」来源筛选需要的源限定键。扫描失败保持未完成，
  /// 页面显示「离线缓存暂不可用」，绝不把未扫描当成「没缓存」。
  Future<void> _scanCache() {
    final pending = _cacheScan;
    if (pending != null) return pending;
    final scan = _runCacheScan().whenComplete(() => _cacheScan = null);
    _cacheScan = scan;
    return scan;
  }

  Future<void> _runCacheScan() async {
    if (mounted && _cacheScanFailed) {
      setState(() => _cacheScanFailed = false);
    }
    final cache = widget.cacheStore;
    try {
      final List<CachedBookSummary> books;
      if (cache is ChapterCacheStore) {
        books = await cache.books();
      } else if (cache == null) {
        books = await ChapterCacheStore.instance.books();
      } else {
        // An injected cache without the summary API cannot answer the scan;
        // mark it complete so the filter is usable with an empty set.
        if (mounted) {
          _cacheScanComplete = true;
          _cacheScanRevision++;
          _presentationChanged();
        }
        return;
      }
      if (!mounted) return;
      _cachedContentKeys = {
        for (final identity in books.map(
          (summary) => bookIdentityFromReaderId(summary.book.id),
        ))
          ShelfIdentity.contentKeyFor(
            'book',
            identity.id,
            source: identity.source,
          ),
      };
      _cacheScanComplete = true;
      _cacheScanRevision++;
      _presentationDirty = true;
      // Rebuild the rows: `cached` is folded into each entry at load time.
      _shelfDirty = true;
      if (_visible) _load();
    } catch (error, stack) {
      AppLog.w('shelf', '离线缓存扫描失败', error: error, stack: stack);
      if (mounted) {
        _cacheScanFailed = true;
        _presentationChanged();
      }
    }
  }

  void _scheduleUpdateRefresh() {
    if (!mounted || !_visible || _updateRefreshScheduled) return;
    _updateRefreshScheduled = true;
    _afterTransition(() {
      _updateRefreshScheduled = false;
      if (mounted && _visible) unawaited(_refreshUpdates());
    });
  }

  /// 可见 / 回前台的重查走最短间隔；下拉刷新用 `force: true` 绕过。
  Future<void> _refreshUpdates({bool force = false}) => _updateChecks.run(
    _checkUpdates,
    interval: widget.updateCheckInterval,
    force: force,
  );

  Future<void> _checkUpdates() async {
    final cache = widget.cacheStore ?? ChapterCacheStore.instance;
    // 更新检测只处理番茄小说：书旗走只读会话、本地导入没有上游目录。
    // 把缺书名/封面的条目排在前面，让导入后尚未补全元数据的书优先补齐。
    final books = <MediaItem>[];
    for (var index = 0; index < _shelf.length; index++) {
      final item = _shelf[index].item;
      if (item.kind == 'book' &&
          PluginManager.instance.usesCore(item.source) &&
          !ImportedBookStore.isLocalBookId(item.id)) {
        books.add(item);
      }
      if (index > 0 && index % 256 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }
    books.sort((a, b) {
      final aMissing =
          a.title.isEmpty ||
          a.title == '未知作品' ||
          a.cover.isEmpty ||
          isCoverUrlExpiredOrExpiring(a.cover);
      final bMissing =
          b.title.isEmpty ||
          b.title == '未知作品' ||
          b.cover.isEmpty ||
          isCoverUrlExpiredOrExpiring(b.cover);
      if (aMissing == bMissing) return 0;
      return aMissing ? -1 : 1;
    });
    var changed = false;
    for (var index = 0; index < books.length; index++) {
      final item = books[index];
      final key = ShelfIdentity.contentKeyOf(item);
      try {
        final book = await cache.savedCatalogue(
          historyStorageKeyFor(item.id, 'book', source: item.source),
        );
        if (!mounted) return;
        if (book != null &&
            book.chapters.length > (_latestChapterCounts[key] ?? 0)) {
          _latestChapterCounts[key] = book.chapters.length;
          changed = true;
        }
      } catch (_) {}
      if (index > 0 && index % 64 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }
    if (!mounted) return;
    // 本地缓存扫描不需要网络：先发现的变化马上刷新，不跟着整轮网络探测等。
    if (changed && _visible) {
      _shelfDirty = true;
      _load();
      changed = false;
    }
    final hasCustomNetworkLoader =
        widget.chapterCountLoader != null ||
        widget.updateBatchLoader != null ||
        widget.updateSnapshotLoader != null;
    if (widget.cacheStore == null || hasCustomNetworkLoader) {
      final network = await (widget.connectivity ?? probeConnectivity)();
      if (network?.online == true) {
        if (widget.chapterCountLoader != null) {
          // 自定义 loader（测试与插件）只有单本入口，保持逐本小批并发。
          changed |= await _probeUpdatesOneByOne(books);
        } else {
          // 优先批量详情（100 本/请求），失败或返回空时自动降级回逐本 `/detail`。
          changed |= await _probeUpdatesBatch(books);
        }
      }
    }
    // One rebuild for the whole sweep instead of one per batch.
    if (!mounted) return;
    if (changed) {
      _shelfDirty = true;
      if (_visible) _load();
    }
  }

  /// 逐本探测：[chapterCountLoader] 是测试与插件的注入点，没有批量入口。
  Future<bool> _probeUpdatesOneByOne(List<MediaItem> books) async {
    var changed = false;
    for (var i = 0; i < books.length; i += 3) {
      if (!mounted || !_visible) break;
      await Future.wait(
        books.skip(i).take(3).map((item) async {
          try {
            final count = await widget.chapterCountLoader!(item.id);
            if (!mounted || count <= 0) return;
            changed |= _applyChapterCount(item, count);
          } catch (_) {
            // 单本更新检测失败不清空进度或阻止其他书籍更新。
          }
        }),
      );
    }
    return changed;
  }

  /// 批量探测：优先一轮 `bookapi/multi-detail` 拿回 100 本的总章数与最新元数据；
  /// 当批量端点抛错或返回空映射时，记诊断日志并自动降级回逐本 `/detail` 探测，
  /// 避免上游批量端点受限时整页更新角标静默失效。
  Future<bool> _probeUpdatesBatch(List<MediaItem> books) async {
    final batchLoader = widget.updateBatchLoader ?? loadBookUpdateSnapshots;
    final singleLoader = widget.updateSnapshotLoader ?? loadBookUpdateSnapshot;
    var changed = false;
    var batchUnavailable = false;

    for (var start = 0; start < books.length; start += _updateProbeBatchSize) {
      if (!mounted || !_visible) break;
      final batch = books
          .skip(start)
          .take(_updateProbeBatchSize)
          .toList(growable: false);
      if (batchUnavailable) {
        changed |= await _probeSnapshotsOneByOne(batch, singleLoader);
        continue;
      }

      Map<String, BookUpdateSnapshot>? snapshots;
      try {
        snapshots = await batchLoader([for (final item in batch) item.id]);
      } catch (error, stack) {
        AppLog.w(
          'shelf',
          '批量更新探测失败（${batch.length} 本），回退逐本探测',
          error: error,
          stack: stack,
        );
        batchUnavailable = true;
      }
      if (!mounted || !_visible) break;

      if (snapshots != null) {
        final hasMatch = batch.any((item) => snapshots!.containsKey(item.id));
        if (!hasMatch) {
          AppLog.w('shelf', '批量更新探测返回空结果（${batch.length} 本），回退逐本探测');
          batchUnavailable = true;
        }
      }

      if (batchUnavailable) {
        changed |= await _probeSnapshotsOneByOne(batch, singleLoader);
        continue;
      }

      for (final item in batch) {
        final snap = snapshots![item.id];
        if (snap == null) continue;
        changed |= await _applyUpdateSnapshot(item, snap);
      }
      // 把解码与落库的 CPU 让回 UI 线程。
      await Future<void>.delayed(Duration.zero);
    }
    return changed;
  }

  Future<bool> _probeSnapshotsOneByOne(
    List<MediaItem> books,
    BookUpdateSnapshotLoader loader,
  ) async {
    var changed = false;
    for (var i = 0; i < books.length; i += 3) {
      if (!mounted || !_visible) break;
      await Future.wait(
        books.skip(i).take(3).map((item) async {
          try {
            final snap = await loader(item.id);
            if (!mounted) return;
            changed |= await _applyUpdateSnapshot(item, snap);
          } catch (error, stack) {
            AppLog.w(
              'shelf',
              '单本更新探测失败: ${item.id}',
              error: error,
              stack: stack,
            );
          }
        }),
      );
    }
    return changed;
  }

  Future<bool> _applyUpdateSnapshot(
    MediaItem item,
    BookUpdateSnapshot snap,
  ) async {
    final countChanged = mounted && snap.chapterCount > 0
        ? _applyChapterCount(item, snap.chapterCount)
        : false;
    final needsMetadata =
        item.title.isEmpty ||
        item.title == '未知作品' ||
        item.author.isEmpty ||
        shouldReplaceShelfCover(
          item.cover,
          snap.cover,
          allowReplaceValid: true,
        );
    if (needsMetadata && ShelfStore.instance.isReady) {
      await ShelfStore.instance.backfillMetadata(
        item,
        title: snap.title,
        cover: snap.cover,
        author: snap.author,
        refreshCover: true,
      );
    }
    return countChanged;
  }

  bool _applyChapterCount(MediaItem item, int count) {
    final key = ShelfIdentity.contentKeyOf(item);
    final changed = _latestChapterCounts[key] != count;
    _latestChapterCounts[key] = count;
    return changed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_visible && state == AppLifecycleState.resumed) {
      _scheduleUpdateRefresh();
    }
  }

  void _load() {
    if (!mounted || !_visible) return;
    if (_shelfRecordsDirty) {
      final records = ShelfStore.instance.records();
      final collection = [
        for (final record in records)
          if (_isVideoKind(record.item.kind)) record,
      ];
      if (!_sameShelfRecords(_shelfRecordSnapshot, records)) {
        _shelfDirty = true;
      }
      if (!_sameShelfRecords(_collectionRecordSnapshot, collection)) {
        _collectionDirty = true;
      }
      _shelfRecordSnapshot = records;
      _collectionRecordSnapshot = collection;
      _shelfRecordsDirty = false;
    }

    var historyChanged = false;
    if (_historySnapshot == null) {
      historyChanged = true;
      final history = _historySnapshot = LibraryStore.instance
          .historySnapshot();
      _historyByIdentity = {
        for (final entry in history)
          ShelfIdentity.contentKeyFor(
            entry['kind']?.toString() ?? 'book',
            historyContentId(entry),
            source: historySource(entry),
          ): entry,
      };
      _browseHistory = [
        for (final entry in history) _ShelfEntry.fromHistory(entry),
      ];
      _shelfDirty = true;
      _collectionDirty = true;
    }
    final rebuildShelf = _shelfDirty;
    final rebuildCollection = _collectionDirty;
    final todayMinutes = _todayReadMinutes();
    final todayChanged = todayMinutes != _todayMinutes;
    final rebuildPage =
        _presentationDirty ||
        todayChanged ||
        (_tab == 0 && rebuildShelf) ||
        (_tab == 1 && historyChanged) ||
        (_tab == 2 && rebuildCollection);

    void applySnapshot() {
      if (rebuildShelf) {
        // All media kinds belong on the shelf; collection is the video subset.
        _shelf = _shelfEntries(_shelfRecordSnapshot, _historyByIdentity);
        _shelfProjectionBuildCount++;
        _shelfEntriesRevision++;
        _invalidateVisibleEntries(0);
      }
      if (rebuildCollection) {
        _collection = _shelfEntries(
          _collectionRecordSnapshot,
          _historyByIdentity,
        );
        _collectionEntriesRevision++;
        _invalidateVisibleEntries(2);
      }
      if (historyChanged) {
        _historyEntriesRevision++;
        _invalidateVisibleEntries(1);
      }
      _shelfDirty = false;
      _collectionDirty = false;
      _presentationDirty = false;
      _todayMinutes = todayMinutes;
      _todayMinutesDirty = false;
      // 选中集合随数据回真：条目在别处被移出 / 删除后，它的键不该继续占着
      // 「已选择 N 本」，也不该把全选判定带偏。
      if (_selected.isNotEmpty) {
        final available = {
          for (final entry in switch (_tab) {
            1 => _browseHistory,
            2 => _collection,
            _ => _shelf,
          })
            entry.selectionKey,
        };
        _selected.removeWhere((key) => !available.contains(key));
      }
    }

    if (rebuildShelf || rebuildCollection || rebuildPage || todayChanged) {
      if (rebuildPage) {
        setState(applySnapshot);
      } else {
        applySnapshot();
      }
    } else {
      _presentationDirty = false;
      _todayMinutes = todayMinutes;
      _todayMinutesDirty = false;
    }
  }

  bool _sameShelfRecords(List<ShelfRecord> left, List<ShelfRecord> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      final first = left[index];
      final second = right[index];
      final a = first.item;
      final b = second.item;
      if (ShelfStore.keyOf(a) != ShelfStore.keyOf(b) ||
          a.id != b.id ||
          first.addedAt != second.addedAt ||
          first.pinnedAt != second.pinnedAt ||
          first.note != second.note ||
          !setEquals(first.editedFields, second.editedFields) ||
          a.title != b.title ||
          a.cover != b.cover ||
          a.author != b.author ||
          a.badge != b.badge ||
          a.ep != b.ep ||
          a.intro != b.intro ||
          a.creationStatus != b.creationStatus ||
          a.wordNumber != b.wordNumber ||
          a.seriesId != b.seriesId ||
          a.episodeId != b.episodeId ||
          !listEquals(a.categories, b.categories)) {
        return false;
      }
    }
    return true;
  }

  Map<String, dynamic>? _historyForItem(
    MediaItem item,
    Map<String, Map<String, dynamic>> byIdentity,
  ) {
    final exact = byIdentity[ShelfIdentity.contentKeyOf(item)];
    if (exact != null || !isVideoKind(item.kind)) return exact;
    // Legacy mobile SeriesDetailPage saved manju entries with kind='video',
    // while playback history kept kind='manju' (or vice versa). Fall back to
    // the sibling video kind so existing shelf records match their history.
    final siblingKind = item.kind == 'manju' ? 'video' : 'manju';
    final contentId = item.seriesId?.isNotEmpty == true
        ? item.seriesId!
        : item.id;
    return byIdentity[ShelfIdentity.contentKeyFor(
      siblingKind,
      contentId,
      source: item.source,
    )];
  }

  /// 书架条目（关联阅读历史取进度/时间），按 contentKey 关联历史，避免
  /// 同数字 id 的番茄 / 书旗互相串进度（design D-M6）。
  List<_ShelfEntry> _shelfEntries(
    List<ShelfRecord> records,
    Map<String, Map<String, dynamic>> byIdentity,
  ) => [
    for (final record in records)
      _ShelfEntry.fromRecord(
        record,
        _historyForItem(record.item, byIdentity),
        latestChapterCount:
            _latestChapterCounts[ShelfIdentity.contentKeyOf(record.item)],
        cached: _isCached(record.item),
      ),
  ];

  bool _isCached(MediaItem item) =>
      _cacheScanComplete &&
      item.kind == 'book' &&
      _cachedContentKeys.contains(ShelfIdentity.contentKeyOf(item));

  int _todayReadMinutes() {
    final now = DateTime.now();
    final key = '${now.year}-${now.month}-${now.day}';
    var seconds = 0.0;
    for (final days in LibraryStore.instance.readTimeSnapshot().values) {
      seconds += days[key] ?? 0;
    }
    return seconds ~/ 60;
  }

  @override
  void dispose() {
    DramaFeaturePreferences.visibility.removeListener(_onDramaChanged);
    WidgetsBinding.instance.removeObserver(this);
    shellVisibleTab.removeListener(_onShellVisibility);
    _historyChanges.removeListener(_historyChanged);
    _readTimeChanges.removeListener(_readTimeChanged);
    _shelfChanges.removeListener(_shelfChanged);
    _viewChanges.removeListener(_presentationChanged);
    _classicLayout.removeListener(_presentationChanged);
    ClassicShelfHeaderPreferences.instance.removeListener(_presentationChanged);
    _groupChanges.removeListener(_presentationChanged);
    _shelfDirectReader.removeListener(_presentationChanged);
    _backCoordinator?.removeBlocker(_editBackBlocker);
    _backCoordinator = null;
    _shelfSearchController.dispose();
    _shelfSearchFocusNode.dispose();
    super.dispose();
  }
}

/// 书架页状态：共享字段与生命周期在 [_LibraryPageStateBase]，动作 / 页头 /
/// 内容区分别由三个 part 文件里的 mixin 提供；这里只留 build。
class _LibraryPageState extends State<LibraryPage>
    with
        WidgetsBindingObserver,
        _LibraryPageStateBase,
        _LibraryPageActions,
        _LibraryShelfChrome,
        _LibraryShelfViews,
        _LibraryClassicChrome,
        _LibraryClassicHeader,
        _LibraryClassicViews {
  @override
  Widget build(BuildContext context) {
    final classic = AppStyleTokens.of(context).isClassic;
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final topInset = featurePadding(context).top;
    final archiveContent = ShelfPerformanceScope(
      shelf3d:
          ShelfViewStore.instance.state.shelf3d &&
          PerformanceScope.of(context).shelf3d,
      child: Column(
        children: [
          if (inDesktopFrame)
            _desktopArchiveHeader(context)
          else ...[
            Padding(
              padding: EdgeInsets.fromLTRB(24, topInset, 24, 0),
              child: _editing ? _editBar(context) : _tabSegments(context),
            ),
            // 一级 tab 与内容区间距 8 → 6（issue #478）：dense 胶囊已经矮了
            // 6dp，再收紧夹缝让顶部整块回到“切换器”的体积。
            const SizedBox(height: 6),
          ],
          Expanded(
            child: TabSwipeArea(
              index: _tab,
              count: _tabTitles.length,
              onSelect: _selectTab,
              onProgress: (value) {
                if (_tabProgress.value != value) {
                  _tabProgress.value = value;
                }
              },
              // 编辑态里横向拖动留给列表自身（多选/滑动删除的起手）。
              enabled: !_editing,
              child: _tab == _cachedTabIndex
                  ? _cachedView()
                  : RefreshIndicator(
                      onRefresh: () async {
                        await _refreshUpdates(force: true);
                        await MultiDeviceSyncService.instance.sync();
                      },
                      child: _content(context),
                    ),
            ),
          ),
        ],
      ),
    );
    return PopScope<Object?>(
      // 编辑态拦下系统返回 / 侧滑：先退出编辑态，而不是把整页 pop 掉。
      // 书架页是 RootShell 保活容器（移动端 Stack+Offstage / 桌面
      // LazyIndexedStack）的一个 child、不是独立路由，
      // 不拦的话返回事件会一路冒泡到根路由 —— 表现就是「侧滑直接退出应用」。
      canPop: !(_visible && _editing),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _visible && _editing) _exitEdit();
      },
      child: classic
          ? _classicPage(context)
          : inDesktopFrame
          ? Scaffold(
              backgroundColor: HomePalette.of(context).canvas,
              bottomNavigationBar: _editing
                  ? _editBottomBar(HomePalette.of(context))
                  : null,
              body: ThemeBackdrop(child: archiveContent),
            )
          : WenkuPage(
              header: _header(context),
              bottomNavigationBar: _editing
                  ? _editBottomBar(HomePalette.of(context))
                  : null,
              child: archiveContent,
            ),
    );
  }
}
