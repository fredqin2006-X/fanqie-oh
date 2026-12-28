import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../../models/media_item.dart';
import '../../../services/ai_reading/ai_book_proofread.dart';
import '../../../services/ai_reading/ai_controller.dart';
import '../../../services/ai_reading/ai_request_foreground.dart';
import '../../../services/api_client.dart';
import '../../../services/chapter_cache_store.dart';
import '../../../services/library_store.dart';
import '../../../services/reader_chapter_order.dart';
import '../../../services/reader_history.dart';
import '../../../services/shuqi_reader_source.dart';
import '../../../widgets/ai_reading/ai_ui.dart';
import '../../../widgets/home/home_design.dart';
import '../../reader_page.dart';
import 'ai_settings_page.dart';

enum _EntryFilter { all, failed, skipped, passed }

enum _BudgetPauseAction { openBudget, stop, currentChapter, wholeBatch }

/// 全本校对：从第一章（或当前章节）逐章跑 AI 校对，报告通过 / 失败 / 跳过。
///
/// 记录与进度属于 [AiBookProofread] 本身（按 bookId 共享），离开页面再回来
/// 仍然能看到原来那批结果，也能接着看正在跑的任务。交互上把范围与缓存、
/// 运行进度、预算暂停、结果筛选和续跑动作都做成显式状态，避免用户面对一个
/// 一键确认后就开始花钱、还不知道怎么停的黑盒。
class AiBookProofreadPage extends StatefulWidget {
  static String routeName(String bookId) => 'ai-proofread/$bookId';

  const AiBookProofreadPage({
    super.key,
    required this.bookId,
    required this.title,
    this.shelfItem,
    this.chapters = const [],
    this.cache,
    this.api,
    this.runner,
    this.aiReadyOverride,
    this.priorLoader,
    this.loadChapters,
    this.budgetSettingsBuilder,
    this.readerBuilder,
  });

  final String bookId;
  final String title;
  final MediaItem? shelfItem;

  /// 源顺序目录；为空时页面自己取（阅读器侧的 AI 面板不持有目录）。
  final List<Chapter> chapters;
  final ChapterCache? cache;
  final ApiClient? api;

  /// 测试/嵌入时可直接注入已经准备好的校对器，跳过共享实例与目录读取。
  final AiBookProofread? runner;
  final bool? aiReadyOverride;
  final Future<AiProofreadPriorHistory> Function(String bookId)? priorLoader;
  final Future<List<List<Chapter>>> Function(String bookId)? loadChapters;

  /// 预算暂停弹窗「调整预算」打开的页面；测试可替换为轻量页面。
  final Widget Function()? budgetSettingsBuilder;

  /// 「在阅读器中打开」的目标页面；测试可替换为轻量页面。
  final Widget Function(BuildContext context, String chapterId, int index)?
  readerBuilder;

  @override
  State<AiBookProofreadPage> createState() => _AiBookProofreadPageState();
}

class _AiBookProofreadPageState extends State<AiBookProofreadPage> {
  late List<Chapter> _sourceChapters = widget.chapters;
  List<Chapter> _chapters = const [];
  VoidCallback? _unsubscribeOrder;
  AiBookProofread? _runner;
  int _currentIndex = -1;
  bool _aiReady = false;
  bool _loading = true;
  bool _pauseDialogOpen = false;
  bool _routeCurrent = false;
  bool _compactHeader = false;
  bool _supportsLiveUpdates = false;
  String? _loadError;
  Set<String> _priorCachedIds = const <String>{};
  _EntryFilter _filter = _EntryFilter.all;
  final Map<String, int> _chapterOrder = <String, int>{};
  ScaffoldMessengerState? _messenger;

  @override
  void initState() {
    super.initState();
    unawaited(
      AiRequestForeground.supportsLiveUpdates().then((supported) {
        if (mounted && supported) setState(() => _supportsLiveUpdates = true);
      }),
    );
    _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
      widget.bookId,
      _onOrderChanged,
    );
    if (widget.runner != null) {
      _runner = widget.runner;
      _runner!.addListener(_onChanged);
    }
    unawaited(_prepare());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (_routeCurrent && !_loading) _syncPauseDialog();
  }

  Future<void> _toggleTracking(AiBookProofread runner) async {
    final enabled = !runner.trackLive;
    runner.setTrackLive(enabled);
    final allowed = !enabled || await AiRequestForeground.canPromote();
    if (!mounted || _runner != runner || runner.trackLive != enabled) return;
    _messenger?.clearSnackBars();
    _messenger?.showSnackBar(
      SnackBar(
        content: Text(
          !enabled
              ? '已切换为普通进度通知'
              : allowed
              ? '校对期间将请求实况跟踪，展示方式由系统决定'
              : '系统未允许实况跟踪，将尝试显示普通进度通知',
        ),
        action: allowed
            ? null
            : SnackBarAction(
                label: '去设置',
                onPressed: () async {
                  final opened =
                      await AiRequestForeground.openPromotionSettings();
                  if (mounted && !opened) {
                    _messenger?.showSnackBar(
                      const SnackBar(content: Text('请在系统的应用通知设置中查看实况权限')),
                    );
                  }
                },
              ),
      ),
    );
  }

  void _onPopInvokedWithResult(bool didPop, Object? result) {
    if (!didPop) return;
    final runner = _runner;
    if (runner == null || !runner.isActive) return;
    final messenger = _messenger;
    if (messenger == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      messenger.clearSnackBars();
      messenger.showSnackBar(
        const SnackBar(content: Text('校对将在后台继续，超出预算时请回本页确认')),
      );
    });
  }

  void _setChapters(List<Chapter> chapters) {
    _chapters = chapters;
    _chapterOrder
      ..clear()
      ..addEntries([
        for (var i = 0; i < chapters.length; i++)
          MapEntry(chapters[i].itemId, i),
      ]);
  }

  Future<void> _reload() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    await _prepare();
  }

  Future<List<Chapter>> _loadDirectory() async {
    final loader = widget.loadChapters;
    final api = widget.api ?? ApiClient.instance;
    final id = widget.bookId;
    final shuqiId = shuqiBookIdFromReaderId(id);
    if (loader == null && shuqiId != null) {
      return loadShuqiDirectory(shuqiId, loader: api.shuqiToc);
    }
    final volumes = await (loader ?? api.directoryChapters)(id);
    return volumes.expand((volume) => volume).toList();
  }

  // Both the background job and a reader opened from a result can outlive
  // this page. Capture only the source, never the State.
  ChapterTextLoader? get _shuqiLoader {
    final id = shuqiBookIdFromReaderId(widget.bookId);
    if (id == null) return null;
    final api = widget.api ?? ApiClient.instance;
    return (chapter) => loadShuqiChapter(id, chapter, loader: api.shuqiChapter);
  }

  // The AI panel can also open without a detail page. Only consult the
  // scoped Shuqi record, never a numeric ID shared by another source.
  Future<String> _shuqiCover() async {
    final cover = widget.shelfItem?.cover ?? '';
    if (cover.isNotEmpty) return cover;
    try {
      final saved = await ReaderHistory(
        LibraryStore.instance,
      ).load(widget.bookId);
      final previous = saved?['cover'];
      if (previous is String && previous.isNotEmpty) return previous;
    } catch (_) {
      // History may be unavailable when reading from the offline library.
    }
    try {
      return (await widget.cache?.cachedBook(widget.bookId))?.cover ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _prepare() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      if (widget.bookId.startsWith('shuqi:') &&
          shuqiBookIdFromReaderId(widget.bookId) == null) {
        setState(() {
          _loading = false;
          _loadError = '书旗书籍 ID 无效';
        });
        return;
      }
      if (_sourceChapters.isEmpty) {
        try {
          final chapters = await _loadDirectory();
          if (!mounted) return;
          _sourceChapters = chapters;
        } catch (_) {
          if (mounted) {
            setState(() {
              _loading = false;
              _loadError = '目录读取失败，请联网后重试';
            });
          }
          return;
        }
      }
      if (_sourceChapters.isEmpty) {
        if (mounted) {
          setState(() {
            _loading = false;
            _loadError = '目录为空，无法校对';
          });
        }
        return;
      }
      if (widget.runner != null) {
        if (!mounted) return;
        _setChapters(
          widget.runner!.chapters.isNotEmpty
              ? widget.runner!.chapters
              : _sourceChapters,
        );
      } else {
        try {
          await ReaderChapterOrder.instance.load();
        } catch (_) {
          if (mounted) {
            setState(() {
              _loading = false;
              _loadError = '目录顺序读取失败，请重试';
            });
          }
          return;
        }
        if (!mounted) return;
        _setChapters(
          ReaderChapterOrder.instance.chapters(widget.bookId, _sourceChapters),
        );
        await _attachRunner();
        if (!mounted) return;
      }
      if (widget.aiReadyOverride != null) {
        _aiReady = widget.aiReadyOverride!;
      } else {
        try {
          await AiReadingController.instance.init();
        } catch (_) {
          // 初始化失败按未就绪处理。
        }
        _aiReady = AiReadingController.instance.isReady;
      }
      try {
        final prior = await (widget.priorLoader ?? loadAiProofreadPriorHistory)(
          widget.bookId,
        );
        _priorCachedIds = prior.cachedChapterIds;
        final runner = _runner;
        if (runner != null && runner.entries.isEmpty) {
          runner.restoreCached(_priorCachedIds);
          runner.restoreFailed(prior.failedErrors);
        }
      } catch (_) {
        _priorCachedIds = const <String>{};
      }
      if (widget.runner == null && _chapters.isNotEmpty) {
        _currentIndex = await _loadCurrentIndex();
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = null;
      });
      _syncPauseDialog();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '页面初始化失败：$error';
      });
    }
  }

  Future<void> _onOrderChanged() async {
    if (!mounted || widget.runner != null) return;
    final chapters = ReaderChapterOrder.instance.chapters(
      widget.bookId,
      _sourceChapters,
    );
    final currentIndex = await _loadCurrentIndex(chapters);
    if (!mounted) return;
    setState(() {
      _setChapters(chapters);
      _currentIndex = currentIndex;
    });
  }

  /// 这本书上次读到的章节；找不到返回 -1。
  Future<int> _loadCurrentIndex([List<Chapter>? chapters]) async {
    try {
      final saved = await ReaderHistory(
        LibraryStore.instance,
      ).load(widget.bookId);
      final id = saved?['chapterId']?.toString() ?? '';
      if (id.isEmpty) return -1;
      return (chapters ?? _chapters).indexWhere(
        (chapter) => chapter.itemId == id,
      );
    } catch (_) {
      return -1;
    }
  }

  /// 拿到共享的校对器并开始监听；页面退出只摘监听，不销毁它。
  Future<void> _attachRunner() async {
    final api = widget.api ?? ApiClient.instance;
    final runner = AiBookProofread.shared(
      bookId: widget.bookId,
      bookTitle: widget.title,
      chapters: _sourceChapters,
      loader:
          _shuqiLoader ??
          (chapter) async {
            final content = await api.chapterContent(chapter.itemId);
            return content.toCacheText();
          },
      cache: widget.cache,
    );
    await runner.prepare();
    if (!mounted) return;
    if (identical(runner, _runner)) return;
    _runner?.removeListener(_onChanged);
    _runner = runner..addListener(_onChanged);
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _syncPauseDialog();
  }

  void _syncPauseDialog() {
    final runner = _runner;
    if (!_routeCurrent || runner == null || _pauseDialogOpen) return;
    if (runner.phase != AiProofreadPhase.pausedBudget) return;
    _pauseDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_routeCurrent ||
          _runner?.phase != AiProofreadPhase.pausedBudget) {
        _pauseDialogOpen = false;
        return;
      }
      unawaited(_showBudgetPauseDialog(runner));
    });
  }

  Future<void> _showBudgetPauseDialog(AiBookProofread runner) async {
    final message = runner.pauseMessage ?? '本次请求将超出预算';
    final chapterTitle = runner.pausedChapterTitle;
    final action = await showDialog<_BudgetPauseAction>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          key: const ValueKey('ai_proofread_budget_dialog'),
          title: const Text('预算已达上限'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message, style: const TextStyle(height: 1.5)),
              const SizedBox(height: 8),
              Text(
                '已完成 ${runner.done} / ${runner.total} 章'
                '${chapterTitle == null ? '' : '；当前章节：$chapterTitle'}。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text('默认不会超出预算继续请求，请选择下一步。', style: theme.textTheme.bodySmall),
            ],
          ),
          actionsOverflowButtonSpacing: 4,
          actions: [
            TextButton(
              key: const ValueKey('ai_proofread_budget_settings'),
              onPressed: () =>
                  Navigator.pop(dialogContext, _BudgetPauseAction.openBudget),
              child: const Text('调整预算'),
            ),
            TextButton(
              key: const ValueKey('ai_proofread_budget_stop'),
              onPressed: () =>
                  Navigator.pop(dialogContext, _BudgetPauseAction.stop),
              child: const Text('停止本次'),
            ),
            TextButton(
              key: const ValueKey('ai_proofread_budget_chapter'),
              onPressed: () => Navigator.pop(
                dialogContext,
                _BudgetPauseAction.currentChapter,
              ),
              child: const Text('继续本章'),
            ),
            FilledButton(
              key: const ValueKey('ai_proofread_budget_all'),
              onPressed: () =>
                  Navigator.pop(dialogContext, _BudgetPauseAction.wholeBatch),
              child: const Text('本次不再提示'),
            ),
          ],
        );
      },
    );
    _pauseDialogOpen = false;
    if (action == _BudgetPauseAction.openBudget) {
      if (!mounted) {
        if (runner.phase == AiProofreadPhase.pausedBudget) runner.stop();
        return;
      }
      final page =
          widget.budgetSettingsBuilder?.call() ?? const AiSettingsPage();
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute<void>(builder: (_) => page));
      if (!mounted) {
        if (runner.phase == AiProofreadPhase.pausedBudget) runner.stop();
        return;
      }
      if (runner.phase == AiProofreadPhase.pausedBudget) _syncPauseDialog();
      return;
    }
    switch (action) {
      case _BudgetPauseAction.openBudget:
        break;
      case _BudgetPauseAction.stop:
        runner.stop();
      case _BudgetPauseAction.currentChapter:
        runner.continueCurrentChapter();
      case _BudgetPauseAction.wholeBatch:
        runner.continueWholeBatch();
      case null:
        // 系统返回键等关闭路径：按最安全的“停止本次”处理。
        if (runner.phase == AiProofreadPhase.pausedBudget) runner.stop();
    }
  }

  @override
  void dispose() {
    _unsubscribeOrder?.call();
    _runner?.removeListener(_onChanged);
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  int _indexOf(String chapterId) => _chapterOrder[chapterId] ?? (1 << 30);

  int _cachedCountInRange(int startIndex) {
    final cached = <String>{
      ..._priorCachedIds,
      for (final entry in _runner?.entries ?? const <AiProofreadEntry>[])
        if (entry.outcome == AiProofreadOutcome.passed) entry.chapterId,
    };
    var count = 0;
    for (var i = startIndex; i < _chapters.length; i++) {
      if (cached.contains(_chapters[i].itemId)) count++;
    }
    return count;
  }

  Future<void> _openScopeSheet({
    required bool fromCurrent,
    required bool restart,
  }) async {
    final runner = _runner;
    if (runner == null || !_aiReady || _chapters.isEmpty || runner.isActive) {
      return;
    }
    var selectedStart = fromCurrent && _currentIndex > 0 ? _currentIndex : 0;
    final reversed = ReaderChapterOrder.instance.isReversed(widget.bookId);
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final palette = HomePalette.of(sheetContext);
            final theme = Theme.of(sheetContext);
            final count = _chapters.length - selectedStart;
            final cached = _cachedCountInRange(selectedStart);
            final pending = count - cached;
            final selected = _chapters[selectedStart];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      restart
                          ? '重新校对全部'
                          : selectedStart > 0
                          ? '从第 ${selectedStart + 1} 章开始校对'
                          : '全本校对',
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: palette.muted,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 72,
                            child: Text(
                              '起始章节',
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '第 ${selectedStart + 1} 章 · ${selected.title}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    height: 1.4,
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey(
                                    'ai_proofread_pick_start',
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 0,
                                    ),
                                    minimumSize: const Size(0, 32),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () async {
                                    final picked = await _pickStartChapter(
                                      selectedStart,
                                    );
                                    if (picked == null ||
                                        !sheetContext.mounted) {
                                      return;
                                    }
                                    setSheetState(() => selectedStart = picked);
                                  },
                                  child: const Text('更改起始章节'),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    _scopeRow(
                      sheetContext,
                      '范围',
                      '第 ${selectedStart + 1} 章 – 第 ${_chapters.length} 章（共 $count 章）',
                    ),
                    _scopeRow(
                      sheetContext,
                      '已有结果',
                      cached > 0 ? '$cached 章命中缓存，不重复请求模型' : '暂无',
                    ),
                    _scopeRow(sheetContext, '待请求', '$pending 章将逐章请求当前模型'),
                    _scopeRow(sheetContext, '预算', '受当前预算限制；超出时会暂停并询问是否继续'),
                    if (restart && runner.entries.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        '开始后将清空当前结果列表并重新校对。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(sheetContext, false),
                            child: const Text('取消'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('ai_proofread_confirm_start'),
                            onPressed: () => Navigator.pop(sheetContext, true),
                            child: const Text('开始校对'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (confirmed != true || !mounted) return;
    if (reversed != ReaderChapterOrder.instance.isReversed(widget.bookId)) {
      _snack('目录顺序已变化，请重新确认校对范围');
      return;
    }
    unawaited(
      runner
          .start(
            confirmedOverBudget: false,
            startIndex: selectedStart,
            startChapterId: _chapters[selectedStart].itemId,
          )
          .catchError((Object error) {
            if (!mounted) return;
            _snack('校对未开始：$error');
          }),
    );
  }

  Future<int?> _pickStartChapter(int current) {
    return showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (pickerContext) {
        final theme = Theme.of(pickerContext);
        final palette = HomePalette.of(pickerContext);
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(pickerContext).height * 0.65,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '选择起始章节',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(pickerContext),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _chapters.length,
                    itemBuilder: (context, index) {
                      final chapter = _chapters[index];
                      final selected = index == current;
                      return ListTile(
                        key: ValueKey(
                          'ai_proofread_pick_chapter_${chapter.itemId}',
                        ),
                        dense: true,
                        selected: selected,
                        leading: SizedBox(
                          width: 32,
                          child: Text(
                            '${index + 1}',
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        title: Text(
                          chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: selected
                            ? Icon(
                                LucideIcons.check,
                                size: 18,
                                color: theme.colorScheme.primary,
                              )
                            : null,
                        onTap: () => Navigator.pop(pickerContext, index),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _scopeRow(BuildContext context, String label, String text) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(color: palette.muted, fontSize: 13.5),
            ),
          ),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5))),
        ],
      ),
    );
  }

  Future<void> _continueRun(AiBookProofread runner) async {
    if (runner.isActive) return;
    final remaining = runner.remainingCount;
    if (remaining <= 0) return;
    final firstId = runner.nextChapterId;
    final firstIndex = firstId == null ? null : _chapterOrder[firstId];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('ai_proofread_continue_dialog'),
        title: const Text('继续校对'),
        content: Text(
          '将校对剩余 $remaining 章'
          '${firstIndex == null ? '' : '（从第 ${firstIndex + 1} 章开始）'}，'
          '按当前模型计费；已完成的结果保留。'
          '超出预算时会暂停并询问。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('ai_proofread_confirm_continue'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('开始继续'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    unawaited(
      runner.continueRun().catchError((Object error) {
        if (!mounted) return;
        _snack('继续校对失败：$error');
      }),
    );
  }

  Future<void> _retryFailed(AiBookProofread runner) async {
    if (runner.isActive || runner.failed == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重试失败章节'),
        content: Text(
          '将重新校对 ${runner.failed} 个失败章节，按当前模型计费；'
          '超出预算时会暂停并询问。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('ai_proofread_confirm_retry_failed'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('开始重试'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    unawaited(
      runner.retryFailed().catchError((Object error) {
        if (!mounted) return;
        _snack('重试失败章节未开始：$error');
      }),
    );
  }

  Future<void> _showEntrySheet(AiProofreadEntry entry) async {
    final runner = _runner;
    if (runner == null) return;
    final title = entry.title;
    final chapterIndex = _chapterOrder[entry.chapterId];
    final canRetry = entry.retryable && !runner.isActive;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final palette = HomePalette.of(sheetContext);
        final theme = Theme.of(sheetContext);
        final (label, icon, color) = _outcomeVisual(theme, entry);
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(icon, size: 18, color: color),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (entry.message != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      entry.message!,
                      style: TextStyle(color: palette.muted, height: 1.5),
                    ),
                  ],
                  if (entry.errorCode != null &&
                      entry.errorCode!.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '错误码：${entry.errorCode}',
                      key: const ValueKey('ai_proofread_entry_error_code'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.muted,
                      ),
                    ),
                  ],
                  if (entry.fromCache) ...[
                    const SizedBox(height: 8),
                    Text(
                      '这条结果直接来自已有缓存，没有重新请求模型。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.muted,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (canRetry) ...[
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const ValueKey('ai_proofread_retry_one'),
                        onPressed: () => Navigator.pop(sheetContext, 'retry'),
                        icon: const Icon(LucideIcons.rotate_cw, size: 18),
                        label: const Text('重新校对本章'),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (chapterIndex != null) ...[
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: const ValueKey('ai_proofread_open_reader'),
                        onPressed: () => Navigator.pop(sheetContext, 'read'),
                        icon: const Icon(LucideIcons.book_open, size: 18),
                        label: const Text('在阅读器中打开'),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('关闭'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (action == 'retry' && mounted) {
      unawaited(
        runner.retryOne(entry.chapterId).catchError((Object error) {
          if (!mounted) return;
          _snack('重新校对本章未开始：$error');
        }),
      );
    }
    if (action == 'read' && mounted && chapterIndex != null) {
      final shuqi = _shuqiLoader;
      final startIndex = shuqi == null
          ? chapterIndex
          : _sourceChapters.indexWhere((c) => c.itemId == entry.chapterId);
      if (startIndex < 0) return;
      final cover = shuqi == null || widget.readerBuilder != null
          ? ''
          : await _shuqiCover();
      if (!mounted) return;
      final page =
          widget.readerBuilder?.call(context, entry.chapterId, chapterIndex) ??
          ReaderPage(
            bookId: widget.bookId,
            title: widget.title,
            cover: cover,
            shelfItem: shuqi == null
                ? null
                : widget.shelfItem?.copyWith(cover: cover),
            chapters: shuqi == null ? _chapters : _sourceChapters,
            startIndex: startIndex,
            localOnly: shuqi != null,
            canRefreshChapter: shuqi == null ? null : true,
            chapterLoader: shuqi,
            chapterCache: shuqi == null ? null : widget.cache,
          );
      unawaited(
        Navigator.of(
          context,
        ).push<void>(MaterialPageRoute<void>(builder: (_) => page)),
      );
    }
  }

  String? _blockedReason() {
    if (!_aiReady) return '未启用 AI 阅读：请先配置模型';
    return _runner?.gateBlockedMessage;
  }

  (String, IconData, Color) _outcomeVisual(
    ThemeData theme,
    AiProofreadEntry entry,
  ) {
    return switch (entry.outcome) {
      AiProofreadOutcome.passed =>
        entry.fromCache
            ? ('已校过', LucideIcons.circle_check, theme.colorScheme.primary)
            : ('通过', LucideIcons.circle_check, theme.colorScheme.primary),
      AiProofreadOutcome.failed => (
        '失败',
        LucideIcons.circle_alert,
        theme.colorScheme.error,
      ),
      AiProofreadOutcome.skipped => (
        '跳过',
        LucideIcons.skip_forward,
        theme.hintColor,
      ),
    };
  }

  String _phaseLabel(AiProofreadPhase phase) => switch (phase) {
    AiProofreadPhase.running => '校对中',
    AiProofreadPhase.stopping => '正在停止…',
    AiProofreadPhase.pausedBudget => '等待确认预算',
    AiProofreadPhase.pausedBlocked => '已暂停',
    AiProofreadPhase.finished => '已完成',
    AiProofreadPhase.idle => '',
  };

  List<AiProofreadEntry> _orderedEntries(List<AiProofreadEntry> entries) {
    final ordered = entries.toList();
    ordered.sort((a, b) {
      final ai = _indexOf(a.chapterId);
      final bi = _indexOf(b.chapterId);
      if (ai != bi) return ai.compareTo(bi);
      return a.chapterId.compareTo(b.chapterId);
    });
    return ordered;
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final collapsed = notification.metrics.pixels > 32;
    if (collapsed != _compactHeader && mounted) {
      setState(() => _compactHeader = collapsed);
    }
    return false;
  }

  String _compactStatusText(AiBookProofread? runner) {
    final processed = runner?.processedCount ?? 0;
    final total = _chapters.length;
    final status = runner == null
        ? ''
        : switch (runner.phase) {
            AiProofreadPhase.running => '校对中',
            AiProofreadPhase.stopping => '正在停止…',
            AiProofreadPhase.pausedBudget => '等待确认预算',
            AiProofreadPhase.pausedBlocked => '已暂停',
            AiProofreadPhase.finished => runner.halted ? '已停止' : '已完成',
            AiProofreadPhase.idle => runner.entries.isEmpty ? '未开始' : '待继续',
          };
    return [
      widget.title,
      status,
      '已处理 $processed/$total 章',
    ].where((part) => part.isNotEmpty).join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = HomePalette.of(context);
    final runner = _runner;
    final active = runner?.isActive ?? false;
    return PopScope<Object?>(
      onPopInvokedWithResult: _onPopInvokedWithResult,
      child: Scaffold(
        appBar: AppBar(
          actions: [
            if (_supportsLiveUpdates && runner != null)
              IconButton(
                tooltip: runner.trackLive ? '关闭实况跟踪' : '开启实况跟踪',
                icon: Icon(
                  runner.trackLive
                      ? Icons.notifications_active
                      : Icons.notifications_outlined,
                ),
                onPressed: () => _toggleTracking(runner),
              ),
          ],
          title: _compactHeader && runner != null
              ? FittedBox(
                  key: const ValueKey('ai_proofread_compact_status'),
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _compactStatusText(runner),
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              : const Text('全本校对'),
          bottom: active
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(
                    key: const ValueKey('ai_proofread_appbar_progress'),
                    value: runner!.fraction,
                  ),
                )
              : null,
        ),
        body: SafeArea(
          child: Builder(
            builder: (context) {
              if (_loading) {
                return const Center(
                  key: ValueKey('ai_proofread_loading'),
                  child: CircularProgressIndicator(),
                );
              }
              if (_loadError != null) return _loadErrorView(theme, palette);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _onScrollNotification,
                      child: CustomScrollView(
                        slivers: [
                          SliverToBoxAdapter(
                            child: _header(theme, palette, runner),
                          ),
                          if (runner != null &&
                              runner.phase != AiProofreadPhase.idle)
                            SliverToBoxAdapter(
                              child: _progressCard(theme, palette, runner),
                            ),
                          if (runner != null && runner.pausedBlocked)
                            SliverToBoxAdapter(
                              child: _blockedCard(theme, palette, runner),
                            ),
                          if (runner != null && runner.entries.isNotEmpty)
                            SliverToBoxAdapter(
                              child: _filterBar(theme, palette, runner),
                            ),
                          ..._resultSlivers(theme, palette, runner),
                        ],
                      ),
                    ),
                  ),
                  _bottomBar(theme, palette, runner),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _loadErrorView(ThemeData theme, HomePalette palette) {
    return Center(
      key: const ValueKey('ai_proofread_error'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.triangle_alert, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text(_loadError ?? '本地数据初始化失败，请重试', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('ai_proofread_retry_load'),
              onPressed: () => unawaited(_reload()),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread? runner,
  ) {
    final phase = runner?.phase;
    final blocked = _blockedReason();
    final entries = runner?.entries ?? const <AiProofreadEntry>[];
    final summaryParts = <String>['共 ${_chapters.length} 章'];
    if (entries.isNotEmpty) {
      summaryParts.add('已处理 ${entries.length} 章');
      if (runner!.passed > 0) summaryParts.add('通过 ${runner.passed}');
      if (runner.failed > 0) summaryParts.add('失败 ${runner.failed}');
      if (runner.skipped > 0) summaryParts.add('跳过 ${runner.skipped}');
    } else {
      summaryParts.add('已有缓存 ${_cachedCountInRange(0)} 章');
    }
    final hint = switch (true) {
      _ when blocked != null => '完成设置后即可开始逐章校对。',
      _ when runner == null => '逐章校对整本正文（与阅读器里的校对同一套），只记录结果，不覆盖正文。',
      _ when entries.isEmpty => '逐章校对整本正文（与阅读器里的校对同一套），只记录结果，不覆盖正文。',
      _ when runner.halted =>
        runner.remainingCount > 0
            ? '已完成的结果已保留，可继续剩余 ${runner.remainingCount} 章。'
            : '已完成的结果已保留。',
      _ => '结果只保存在本机；命中缓存的章节不会重新请求模型。',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (phase != null && phase != AiProofreadPhase.idle) ...[
                const SizedBox(width: 8),
                AiStatusPill(
                  label: runner!.pausedBlocked
                      ? '已暂停'
                      : runner.halted && phase == AiProofreadPhase.finished
                      ? '已停止'
                      : _phaseLabel(phase),
                  tone: switch (phase) {
                    AiProofreadPhase.running => AiStatusTone.ok,
                    AiProofreadPhase.pausedBudget => AiStatusTone.warn,
                    AiProofreadPhase.pausedBlocked => AiStatusTone.warn,
                    AiProofreadPhase.stopping => AiStatusTone.warn,
                    AiProofreadPhase.finished =>
                      runner.halted ? AiStatusTone.warn : AiStatusTone.ok,
                    AiProofreadPhase.idle => AiStatusTone.neutral,
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            summaryParts.join(' · '),
            key: const ValueKey('ai_proofread_summary'),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text(
            hint,
            style: theme.textTheme.bodySmall?.copyWith(color: palette.muted),
          ),
          if (blocked != null && !(runner?.isActive ?? false)) ...[
            const SizedBox(height: 8),
            _gateBanner(theme, palette, blocked),
          ],
        ],
      ),
    );
  }

  Widget _gateBanner(ThemeData theme, HomePalette palette, String blocked) {
    final canOpenSettings = !_aiReady || !blocked.contains('本书未开启');
    return Container(
      key: const ValueKey('ai_proofread_gate_banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.info, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(child: Text(blocked, style: theme.textTheme.bodySmall)),
          TextButton(
            key: const ValueKey('ai_proofread_gate_action'),
            onPressed: canOpenSettings
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const AiSettingsPage()),
                  )
                : () => Navigator.of(context).maybePop(),
            child: Text(canOpenSettings ? '去配置' : '返回设置'),
          ),
        ],
      ),
    );
  }

  Widget _progressCard(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread runner,
  ) {
    final currentTitle =
        runner.pausedChapterTitle ?? runner.currentChapterTitle;
    final active = runner.isActive;
    final processed = runner.processedCount;
    final bookTotal = _chapters.length;
    final overallRatio = bookTotal == 0
        ? 0.0
        : (processed / bookTotal).clamp(0.0, 1.0);
    final headline = switch (runner.phase) {
      AiProofreadPhase.running when runner.loadingComments => '正在加载读者留言…',
      AiProofreadPhase.running =>
        '正在校对 第 ${(runner.done + 1).clamp(1, runner.total)} / ${runner.total} 章',
      AiProofreadPhase.stopping => '正在停止…',
      AiProofreadPhase.pausedBudget => '等待确认预算',
      AiProofreadPhase.pausedBlocked => '已暂停',
      AiProofreadPhase.finished => '已处理 $processed / $bookTotal 章',
      AiProofreadPhase.idle => '',
    };
    final trailing = active
        ? '本轮 ${runner.done} / ${runner.total}'
        : _formatPercent(overallRatio);
    final progressValue = active ? runner.fraction : overallRatio;
    return Container(
      key: const ValueKey('ai_proofread_progress_card'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  headline,
                  key: const ValueKey('ai_proofread_progress_title'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                trailing,
                key: const ValueKey('ai_proofread_progress_trailing'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: palette.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            key: const ValueKey('ai_proofread_progress'),
            value: progressValue,
          ),
          if (currentTitle != null && currentTitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '当前：$currentTitle',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: palette.muted),
            ),
          ],
          if (runner.budgetOverridden) ...[
            const SizedBox(height: 6),
            Text(
              '已忽略预算限制：本批次继续',
              key: const ValueKey('ai_proofread_budget_override_note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatPercent(double ratio) {
    final percent = ratio * 100;
    if (percent <= 0) return '0%';
    if (percent < 1) return '${percent.toStringAsFixed(1)}%';
    return '${percent.round()}%';
  }

  Widget _blockedCard(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread runner,
  ) {
    return Container(
      key: const ValueKey('ai_proofread_blocked_banner'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.circle_pause, size: 18, color: palette.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  runner.pauseMessage ?? 'AI 阅读设置已变化，校对已暂停',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('ai_proofread_blocked_resume'),
            onPressed: () async {
              final resumed = await runner.resumeAfterBlocked();
              if (!mounted || resumed) return;
              _snack(runner.pauseMessage ?? '设置仍未恢复，无法继续');
            },
            icon: const Icon(LucideIcons.play, size: 18),
            label: const Text('继续校对'),
          ),
        ],
      ),
    );
  }

  Widget _filterBar(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread runner,
  ) {
    final items = <(_EntryFilter, String, int)>[
      (_EntryFilter.all, '全部', runner.entries.length),
      (_EntryFilter.failed, '失败', runner.failed),
      (_EntryFilter.skipped, '跳过', runner.skipped),
      (_EntryFilter.passed, '通过', runner.passed),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(child: _filterSegment(theme, palette, items[i])),
          ],
        ],
      ),
    );
  }

  Widget _filterSegment(
    ThemeData theme,
    HomePalette palette,
    (_EntryFilter, String, int) item,
  ) {
    final (filter, label, count) = item;
    final selected = _filter == filter;
    final accent = theme.colorScheme.primary;
    final foreground = selected
        ? accent
        : count == 0
        ? palette.muted
        : palette.ink;
    return Semantics(
      button: true,
      selected: selected,
      label: '$label $count',
      child: InkWell(
        key: ValueKey('ai_proofread_filter_${filter.name}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _filter = filter),
        child: Container(
          height: 40,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: palette.eink ? 0 : 0.10)
                : palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? (palette.eink
                        ? palette.ink
                        : accent.withValues(alpha: 0.42))
                  : palette.line,
              width: selected ? 1 : 0.6,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '$label $count',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 13,
                height: 1.1,
                color: foreground,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _resultSlivers(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread? runner,
  ) {
    final all = _orderedEntries(runner?.entries ?? const <AiProofreadEntry>[]);
    if (all.isEmpty) {
      final blocked = _blockedReason();
      final message = blocked != null
          ? '处理上方提示后即可开始校对'
          : _aiReady
          ? '点「开始全本校对」逐章检查整本书'
          : 'AI 阅读未就绪';
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            key: const ValueKey('ai_proofread_empty'),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
        ),
      ];
    }
    final filtered = all
        .where((entry) {
          return switch (_filter) {
            _EntryFilter.all => true,
            _EntryFilter.failed => entry.outcome == AiProofreadOutcome.failed,
            _EntryFilter.skipped => entry.outcome == AiProofreadOutcome.skipped,
            _EntryFilter.passed => entry.outcome == AiProofreadOutcome.passed,
          };
        })
        .toList(growable: false);
    if (filtered.isEmpty) {
      final label = switch (_filter) {
        _EntryFilter.all => '',
        _EntryFilter.failed => '失败',
        _EntryFilter.skipped => '跳过',
        _EntryFilter.passed => '通过',
      };
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            key: const ValueKey('ai_proofread_empty_filter'),
            child: Text('没有$label的章节', style: theme.textTheme.bodyMedium),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        sliver: SliverList(
          key: const ValueKey('ai_proofread_list'),
          delegate: SliverChildBuilderDelegate((context, index) {
            if (index.isOdd) {
              return Divider(height: 1, color: palette.line);
            }
            final entry = filtered[index ~/ 2];
            final (label, icon, color) = _outcomeVisual(theme, entry);
            return ListTile(
              key: ValueKey('ai_proofread_entry_${entry.chapterId}'),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 2,
              ),
              leading: Icon(icon, size: 20, color: color),
              title: Text(
                entry.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: entry.message == null
                  ? null
                  : Text(
                      entry.message!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: AiStatusPill(
                label: label,
                tone: switch (entry.outcome) {
                  AiProofreadOutcome.passed => AiStatusTone.ok,
                  AiProofreadOutcome.failed => AiStatusTone.error,
                  AiProofreadOutcome.skipped => AiStatusTone.neutral,
                },
              ),
              onTap: () => unawaited(_showEntrySheet(entry)),
            );
          }, childCount: filtered.length * 2 - 1),
        ),
      ),
    ];
  }

  ButtonStyle _barFilledStyle(ThemeData theme) => FilledButton.styleFrom(
    minimumSize: const Size.fromHeight(44),
    padding: const EdgeInsets.symmetric(horizontal: 6),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
  );

  ButtonStyle _barOutlinedStyle(ThemeData theme) => OutlinedButton.styleFrom(
    minimumSize: const Size.fromHeight(44),
    padding: const EdgeInsets.symmetric(horizontal: 6),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
    side: BorderSide(color: theme.colorScheme.outline.withValues(alpha: 0.45)),
  );

  Widget _barLabel(String text) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(text, maxLines: 1, softWrap: false),
  );

  Widget _barSlot({required int flex, required Widget child}) => Expanded(
    flex: flex,
    child: SizedBox(height: 44, child: child),
  );

  Widget _bottomBar(
    ThemeData theme,
    HomePalette palette,
    AiBookProofread? runner,
  ) {
    final blocked = _blockedReason();
    final slots = <Widget>[];
    Widget filled({
      required String keyName,
      required String label,
      required VoidCallback? onPressed,
      int flex = 1,
    }) => _barSlot(
      flex: flex,
      child: FilledButton(
        key: ValueKey(keyName),
        style: _barFilledStyle(theme),
        onPressed: onPressed,
        child: _barLabel(label),
      ),
    );
    Widget outlined({
      required String keyName,
      required String label,
      required VoidCallback? onPressed,
      int flex = 1,
    }) => _barSlot(
      flex: flex,
      child: OutlinedButton(
        key: ValueKey(keyName),
        style: _barOutlinedStyle(theme),
        onPressed: onPressed,
        child: _barLabel(label),
      ),
    );

    if (runner != null && runner.isActive) {
      slots.add(
        filled(
          keyName: 'ai_proofread_stop',
          label: runner.stopping ? '正在停止…' : '停止校对',
          onPressed: runner.stopping ? null : runner.stop,
        ),
      );
    } else if (blocked != null) {
      slots.add(
        filled(keyName: 'ai_proofread_start', label: '开始全本校对', onPressed: null),
      );
    } else if (runner != null && runner.canContinue) {
      slots.add(
        filled(
          keyName: 'ai_proofread_continue',
          label: '继续校对',
          onPressed: _loading || _chapters.isEmpty
              ? null
              : () => unawaited(_continueRun(runner)),
          flex: 4,
        ),
      );
      if (runner.failed > 0) {
        slots.add(const SizedBox(width: 8));
        slots.add(
          outlined(
            keyName: 'ai_proofread_retry_failed',
            label: '重试失败（${runner.failed}）',
            onPressed: () => unawaited(_retryFailed(runner)),
            flex: 4,
          ),
        );
      }
      slots.add(const SizedBox(width: 8));
      slots.add(
        outlined(
          keyName: 'ai_proofread_restart',
          label: '重新校对',
          onPressed: () =>
              unawaited(_openScopeSheet(fromCurrent: false, restart: true)),
          flex: 3,
        ),
      );
    } else if (runner != null && runner.failed > 0) {
      slots.addAll([
        filled(
          keyName: 'ai_proofread_retry_failed',
          label: '重试失败（${runner.failed}）',
          onPressed: () => unawaited(_retryFailed(runner)),
        ),
        const SizedBox(width: 8),
        outlined(
          keyName: 'ai_proofread_restart',
          label: '重新校对',
          onPressed: () =>
              unawaited(_openScopeSheet(fromCurrent: false, restart: true)),
        ),
      ]);
    } else if (runner != null && runner.entries.isNotEmpty) {
      slots.addAll([
        filled(
          keyName: 'ai_proofread_done',
          label: '完成',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 8),
        outlined(
          keyName: 'ai_proofread_restart',
          label: '重新校对',
          onPressed: () =>
              unawaited(_openScopeSheet(fromCurrent: false, restart: true)),
        ),
      ]);
    } else {
      final canStart = _aiReady && !_loading && _chapters.isNotEmpty;
      if (_currentIndex > 0) {
        slots.addAll([
          filled(
            keyName: 'ai_proofread_start',
            label: '开始全本校对',
            onPressed: canStart
                ? () => unawaited(
                    _openScopeSheet(fromCurrent: false, restart: false),
                  )
                : null,
            flex: 5,
          ),
          const SizedBox(width: 8),
          outlined(
            keyName: 'ai_proofread_from_current',
            label: '从第 ${_currentIndex + 1} 章开始',
            onPressed: canStart
                ? () => unawaited(
                    _openScopeSheet(fromCurrent: true, restart: false),
                  )
                : null,
            flex: 4,
          ),
        ]);
      } else {
        slots.add(
          filled(
            keyName: 'ai_proofread_start',
            label: '开始全本校对',
            onPressed: canStart
                ? () => unawaited(
                    _openScopeSheet(fromCurrent: false, restart: false),
                  )
                : null,
          ),
        );
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.line)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: slots,
        ),
      ),
    );
  }
}
