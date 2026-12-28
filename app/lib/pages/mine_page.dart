import '../widgets/tablet_layout.dart';
import '../widgets/theme_backdrop.dart';
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/reading_stats.dart';
import '../services/app_style_tokens.dart';
import '../services/book_open_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/drama_feature_preferences.dart';
import '../services/library_store.dart';
import '../widgets/mine/mine_recent_activity.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/mine/classic_mine_entries.dart';
import '../widgets/mine/classic_mine_heatmap.dart';
import '../widgets/mine/classic_mine_summary.dart';
import '../widgets/mine/classic_mine_top_books.dart';
import '../widgets/mine/mine_entries.dart';
import '../widgets/settings/settings_widgets.dart' show SurfacePanel;
import '../widgets/mine/minimal_mine_page.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';
import 'reading_statistics_page.dart';
import 'settings_page.dart';

/// Keep one page state across presentations. Archive has a separate stats route.
class MinePage extends StatefulWidget {
  const MinePage({super.key});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  List<Map<String, dynamic>> _history = const [];
  ReadingStats _stats = ReadingStats.empty;
  Listenable? _historyChanges;
  Listenable? _readTimeChanges;
  Timer? _reloadTimer;
  bool _visible = false;
  bool _showStats = false;
  bool _storeDirty = true;

  @override
  void initState() {
    super.initState();
    DramaFeaturePreferences.visibility.addListener(_onDramaChanged);
  }

  void _onDramaChanged() => setState(() {});

  void _bindStore() {
    final store = LibraryStore.instance;
    if (_historyChanges != null || !store.isInitialized) return;
    _historyChanges = store.historyListenable..addListener(_scheduleReload);
    _readTimeChanges = store.readTimeListenable..addListener(_timeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindStore();
    final showStats = AppStyleTokens.of(context).isClassic;
    if (_showStats != showStats) _storeDirty = true;
    _showStats = showStats;
    final visible = TickerMode.valuesOf(context).enabled;
    final becameVisible = visible && !_visible;
    _visible = visible;
    if (!visible) {
      _reloadTimer?.cancel();
    } else if (becameVisible || _storeDirty) {
      _reload();
    }
  }

  void _timeChanged() {
    if (_showStats) _scheduleReload();
  }

  void _scheduleReload() {
    _storeDirty = true;
    _reloadTimer?.cancel();
    if (_visible) {
      _reloadTimer = Timer(const Duration(milliseconds: 250), _reload);
    }
  }

  void _reload() {
    if (!mounted || !_visible) return;
    _reloadTimer?.cancel();
    final store = LibraryStore.instance;
    // 装配降级时 store 可能还没就绪：保留 dirty，等下一次依赖变化再算，
    // 否则经典「我的」会一直停在空统计。
    if (!store.isInitialized) return;
    _storeDirty = false;
    setState(() {
      _history = store.historySnapshot();
      if (_showStats) {
        _stats = ReadingStats.from(
          history: _history,
          readTime: store.readTimeSnapshot(),
          readTimeKinds: store.readTimeKindSnapshot(),
        );
      }
    });
  }

  @override
  void dispose() {
    DramaFeaturePreferences.visibility.removeListener(_onDramaChanged);
    _reloadTimer?.cancel();
    _historyChanges?.removeListener(_scheduleReload);
    _readTimeChanges?.removeListener(_timeChanged);
    super.dispose();
  }

  // 刷新节奏（250ms 防抖 + TickerMode 可见性门）与 reading_statistics_page
  // 同构；两处抽取见后续 issue。
  void _openEntry(Map<String, dynamic> entry) => openBookDetail(
    context,
    mineHistoryItem(entry),
    entry: BookOpenEntry.shelf,
  );

  @override
  Widget build(BuildContext context) {
    final style = AppStyleTokens.of(context);
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final recent = MineRecentActivity(history: _history);
    if (style.isMinimal) {
      final today = DateUtils.dateOnly(DateTime.now());
      final rank = _stats.rank
          .where(
            (item) => DramaFeaturePreferences.allowsKind(
              item.entry['kind']?.toString(),
            ),
          )
          .toList();
      return MinimalMinePage(
        recent: recent,
        stats: _stats,
        today: today,
        rank: rank,
        onOpenEntry: _openEntry,
        inDesktopFrame: inDesktopFrame,
      );
    }
    if (style.isClassic) {
      final palette = HomePalette.of(context);
      final today = DateUtils.dateOnly(DateTime.now());
      final rank = _stats.rank
          .where(
            (item) => DramaFeaturePreferences.allowsKind(
              item.entry['kind']?.toString(),
            ),
          )
          .toList();
      if (isWindowsDesktop || TabletLayout.activeOf(context)) {
        return Scaffold(
          backgroundColor: palette.canvas,
          appBar: inDesktopFrame
              ? null
              : AppBar(
                  title: const Text('我的'),
                  centerTitle: false,
                  backgroundColor: palette.canvas,
                  surfaceTintColor: Colors.transparent,
                  scrolledUnderElevation: 0,
                  actions: [
                    IconButton(
                      key: const ValueKey('classic-mine-settings'),
                      tooltip: '应用设置',
                      icon: const Icon(LucideIcons.settings, size: 21),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsPage(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
          body: ThemeBackdrop(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 960;
                final desktopTopBar = inDesktopFrame
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                          children: [
                            Text(
                              '我的',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: palette.ink,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              key: const ValueKey('classic-mine-settings'),
                              tooltip: '应用设置',
                              icon: Icon(
                                LucideIcons.settings,
                                size: 20,
                                color: palette.ink,
                              ),
                              onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => const SettingsPage(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink();
                if (wide) {
                  return ListView(
                    key: const PageStorageKey('my-page-classic'),
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1180),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              desktopTopBar,
                              Row(
                                key: const Key('windows-mine-two-column'),
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 6,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        ClassicMineSummary(
                                          stats: _stats,
                                          today: today,
                                        ),
                                        recent,
                                        ClassicMineHeatmap(
                                          stats: _stats,
                                          today: today,
                                        ),
                                        ClassicMineTopBooks(
                                          rank: rank,
                                          onOpen: _openEntry,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 24),
                                  const Expanded(
                                    flex: 4,
                                    child: ClassicMineEntries(),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                }
                return ListView(
                  key: const PageStorageKey('my-page-classic'),
                  padding: EdgeInsets.fromLTRB(
                    16,
                    inDesktopFrame ? 16 : 0,
                    16,
                    homeBottomClearance(context),
                  ),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            desktopTopBar,
                            ClassicMineSummary(stats: _stats, today: today),
                            recent,
                            ClassicMineHeatmap(stats: _stats, today: today),
                            ClassicMineTopBooks(rank: rank, onOpen: _openEntry),
                            const ClassicMineEntries(),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      }
      final background =
          palette.dark ||
              palette.custom != null ||
              palette.eink ||
              palette.isStudy
          ? palette.canvas
          : const Color(0xfff7f5f1);
      return Scaffold(
        backgroundColor: background,
        appBar: AppBar(
          toolbarHeight: 72,
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 30,
                  padding: const EdgeInsets.only(bottom: 3),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: palette.ink)),
                  ),
                  child: Icon(LucideIcons.user, size: 23, color: palette.ink),
                ),
              ),
              const SizedBox(width: 14),
              Text(
                '我的',
                style: TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w700,
                  color: palette.ink,
                ),
              ),
            ],
          ),
          centerTitle: false,
          backgroundColor: background,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          actions: [
            IconButton(
              key: const ValueKey('classic-mine-settings'),
              tooltip: '应用设置',
              icon: Icon(LucideIcons.settings, size: 21, color: palette.ink),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
              ),
            ),
            const SizedBox(width: 6),
          ],
        ),
        body: ThemeBackdrop(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 600dp 起按平板处理,更窄才启用手机顺序。
              final phone = constraints.maxWidth < 600;
              return ListView(
                key: const PageStorageKey('my-page-classic'),
                padding: EdgeInsets.only(bottom: homeBottomClearance(context)),
                children: [
                  ClassicMineSummary(
                    stats: _stats,
                    today: today,
                    onOpenStatistics: phone
                        ? () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => const ReadingStatisticsPage(),
                            ),
                          )
                        : null,
                  ),
                  recent,
                  if (phone) ...[
                    const ClassicMinePrimaryTools(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        homeGutter,
                        16,
                        homeGutter,
                        0,
                      ),
                      child: SurfacePanel(
                        radius: 16,
                        child: ClassicMineHeatmap(
                          stats: _stats,
                          today: today,
                          inPanel: true,
                        ),
                      ),
                    ),
                  ] else
                    ClassicMineHeatmap(stats: _stats, today: today),
                  ClassicMineTopBooks(
                    rank: rank,
                    onOpen: _openEntry,
                    previewCount: phone
                        ? 3
                        : ClassicMineTopBooks.defaultPreviewCount,
                  ),
                  ClassicMineEntries(showTools: !phone),
                ],
              );
            },
          ),
        ),
      );
    }
    if (isWindowsDesktop || TabletLayout.activeOf(context)) {
      final palette = HomePalette.of(context);
      final statsEntry = FeatureEntry(
        key: const ValueKey('mine-statistics'),
        title: '统计',
        subtitle: '阅读记录、藏书与阅读时长',
        icon: CupertinoIcons.chart_bar,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => const ReadingStatisticsPage(),
          ),
        ),
      );
      Widget buildDesktopBody() => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 920;
          if (wide) {
            return ListView(
              key: const PageStorageKey('my-page'),
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (inDesktopFrame) ...[
                          const ArchiveMasthead(
                            title: '我的',
                            code: '04 / PERSONAL ARCHIVE',
                          ),
                          const SizedBox(height: 16),
                        ],
                        Row(
                          key: const Key('windows-mine-two-column'),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 5,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const _LocalIdentityPanel(),
                                  recent,
                                  SizedBox(height: style.sectionGap),
                                  statsEntry,
                                ],
                              ),
                            ),
                            const SizedBox(width: 20),
                            const Expanded(flex: 6, child: MineEntries()),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          }
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                key: const PageStorageKey('my-page'),
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  if (inDesktopFrame) ...[
                    const ArchiveMasthead(
                      title: '我的',
                      code: '04 / PERSONAL ARCHIVE',
                    ),
                    const SizedBox(height: 16),
                  ],
                  const _LocalIdentityPanel(),
                  recent,
                  SizedBox(height: style.sectionGap),
                  statsEntry,
                  SizedBox(height: style.entryGap),
                  const MineEntries(),
                ],
              ),
            ),
          );
        },
      );
      if (inDesktopFrame) {
        return Scaffold(
          backgroundColor: palette.canvas,
          body: ThemeBackdrop(child: buildDesktopBody()),
        );
      }
      return WenkuPage(
        header: const Align(
          alignment: Alignment.centerLeft,
          child: ArchiveMasthead(title: '我的', code: '04 / PERSONAL ARCHIVE'),
        ),
        child: Padding(
          padding: EdgeInsets.only(top: featurePadding(context).top),
          child: buildDesktopBody(),
        ),
      );
    }
    return WenkuPage(
      header: const Align(
        alignment: Alignment.centerLeft,
        child: ArchiveMasthead(title: '我的', code: '04 / PERSONAL ARCHIVE'),
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: const PageStorageKey('my-page'),
            padding: featurePadding(
              context,
            ).copyWith(bottom: DockLayout.scrollPaddingOf(context)),
            children: [
              const _LocalIdentityPanel(),
              recent,
              SizedBox(height: style.sectionGap),
              FeatureEntry(
                key: const ValueKey('mine-statistics'),
                title: '统计',
                subtitle: '阅读记录、藏书与阅读时长',
                icon: CupertinoIcons.chart_bar,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const ReadingStatisticsPage(),
                  ),
                ),
              ),
              SizedBox(height: style.entryGap),
              const MineEntries(),
            ],
          ),
        ),
      ),
    );
  }
}

class _LocalIdentityPanel extends StatelessWidget {
  const _LocalIdentityPanel();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ContentPanel(
      key: const ValueKey('mine-local-identity'),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.asset(
              'assets/images/app_logo.webp',
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              cacheWidth: (56 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              cacheHeight: (56 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              excludeFromSemantics: true,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '番茄OH',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 7),
                Text(
                  '本地阅读档案 · 小说、短剧、漫画与听书',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
