import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/media_item.dart';
import '../api_client.dart';
import '../chapter_cache_store.dart';
import '../chapter_text_formatter.dart';
import '../reader_chapter_order.dart';
import 'ai_chapter_snapshot.dart';
import 'ai_comment_hints.dart';
import 'ai_controller.dart';
import 'ai_coordinator.dart';
import 'ai_models.dart';
import 'ai_request_foreground.dart';
import 'ai_client.dart';

/// 全本校对里单章的结论。
enum AiProofreadOutcome {
  /// 模型返回且全部修改通过校验（含直接命中正式缓存）。
  passed,

  /// 没有真正校对：AI 未启用、正文为空或不可校验。
  skipped,

  /// 请求、正文读取或校验失败。
  failed,
}

/// 全本校对的运行阶段。页面上的按钮、进度和暂停面板都由它驱动。
enum AiProofreadPhase {
  /// 还没有开始，或只恢复了历史缓存。
  idle,

  /// 正在逐章校对。
  running,

  /// 用户已点停止，正在等当前请求/正文加载收尾。
  stopping,

  /// 当前章超出预算，等待用户选择停止、继续本章还是整批继续。
  pausedBudget,

  /// 运行途中 AI 阅读被关闭、停用或撤回云端同意。
  pausedBlocked,

  /// 本批次结束（全部完成或被停止）。
  finished,
}

class AiProofreadEntry {
  const AiProofreadEntry({
    required this.chapterId,
    required this.title,
    required this.outcome,
    this.message,
    this.errorCode,
    this.fromCache = false,
  });

  final String chapterId;
  final String title;
  final AiProofreadOutcome outcome;
  final String? message;

  /// 失败时保留的原始错误码，详情里展示，列表用中文原因。
  final String? errorCode;

  /// 直接命中正式缓存，没有发出新的模型请求。
  final bool fromCache;

  bool get retryable => outcome != AiProofreadOutcome.passed;
}

/// 把 AI 错误码映射成用户能看懂的中文原因；未知错误码返回 null。
String? aiProofreadFriendlyError(String? code) {
  final key = (code ?? '').trim().toUpperCase();
  if (key.isEmpty) return null;
  if (key.startsWith('HTTP_')) {
    final status = int.tryParse(key.substring(5));
    if (status == 401 || status == 403) return '登录或 API Key 无效';
    if (status == 429) return '请求过于频繁';
    if (status != null && status >= 500) return '服务商暂时不可用';
    return '服务商返回错误';
  }
  return switch (key) {
    'TIMEOUT' || 'STREAM_TIMEOUT' => '请求超时',
    'AUTH_ERROR' => '登录或 API Key 无效',
    'MISSING_KEY' => '还没有填写 API Key',
    'MISSING_MODEL' => '还没有选择模型',
    'PROVIDER_MISSING' => '还没有配置提供商',
    'NETWORK_ERROR' => '网络连接失败',
    'REQUEST_ABORTED' => '请求已停止',
    'RATE_LIMITED' => '请求过于频繁',
    'SERVER_ERROR' || 'API_ERROR' || 'REQUEST_REJECTED' => '服务商暂时不可用',
    'OUTPUT_VALIDATION_FAILED' => '校对结果未通过校验',
    'FINISH_REASON_LENGTH' => '模型输出被长度限制截断',
    'FINISH_REASON_CONTENT_FILTER' || 'REFUSAL' => '模型拒绝或过滤了内容',
    'RESPONSE_EMPTY' => '模型未返回内容',
    'REDIRECT_BLOCKED' => '服务商返回重定向，已阻止',
    'INSECURE_BASE_URL' || 'INVALID_BASE_URL' => '服务地址不安全或无效',
    'SCHEMA_UNVERIFIED' => '模型端点未通过能力测试',
    'MODEL_OR_ENDPOINT_NOT_FOUND' => '模型或端点不存在',
    'CONSENT_REQUIRED' => '需要同意上传章节正文与读者评论',
    'DISABLED' => 'AI 阅读未开启',
    'DEVICE_DISABLED' => '本机已停用 AI 请求',
    'BUDGET_CONFIRM' || 'BUDGET_EXCEEDED' => '已达预算上限',
    'EXCEPTION' => '请求出现异常',
    'INTERRUPTED' => '应用异常退出，上次未完成',
    'STORAGE_FAILED' => '本地存储写入失败',
    _ => null,
  };
}

/// 开始整本/局部校对前用到的校对历史：已通过的缓存章节与上次失败的章节。
class AiProofreadPriorHistory {
  const AiProofreadPriorHistory({
    this.cachedChapterIds = const <String>{},
    this.failedErrors = const <String, String?>{},
  });

  final Set<String> cachedChapterIds;

  /// chapterId -> 上次失败的错误码（可能为空）。
  final Map<String, String?> failedErrors;
}

/// 读取一本书已有的校对状态，用于显示“已有 N 章命中缓存”和恢复结果列表。
Future<AiProofreadPriorHistory> loadAiProofreadPriorHistory(
  String bookId,
) async {
  try {
    final controller = AiReadingController.instance;
    await controller.init();
    final statuses = await controller.chapterStatuses(bookId);
    final cached = <String>{};
    final failed = <String, String?>{};
    for (final status in statuses) {
      if (status.state == AiChapterCheckState.checked &&
          (status.canonicalHash ?? '').isNotEmpty) {
        cached.add(status.chapterId);
      } else if (status.state == AiChapterCheckState.failed) {
        failed[status.chapterId] = status.errorCode;
      }
    }
    return AiProofreadPriorHistory(
      cachedChapterIds: cached,
      failedErrors: failed,
    );
  } catch (_) {
    return const AiProofreadPriorHistory();
  }
}

/// 发一次章节校对请求。返回值语义与 [AiReadingController.requestChapter]
/// 一致；[confirmedOverBudget] 仅在用户于预算暂停面板明确选择继续时传 true。
///
/// 读者留言通过 [commentsLoader] 惰性传入：coordinator 只在正式缓存未命中、
/// 预算/开关/授权等门禁都通过且准备真正请求模型时才调用它，命中缓存或被
/// 门禁拦下时不会去碰段评接口。
typedef AiProofreadRequester =
    Future<AiTaskResult?> Function({
      required String bookId,
      required String chapterId,
      required String chapterTitle,
      required ChapterContent content,
      required String? chapterVersion,
      required bool confirmedOverBudget,
      required Future<List<AiReaderComment>> Function() commentsLoader,
      Future<void>? cancelTrigger,
    });

/// 为全本校对的某一章读取交给模型的读者留言。
typedef AiProofreadCommentLoader =
    Future<List<AiReaderComment>> Function({
      required String bookId,
      required Chapter chapter,
      required ChapterContent content,
    });

/// 取消某一章在途请求。
typedef AiProofreadCanceller = void Function(String chapterId);

/// 开始前的整体闸门：返回 null 表示可以请求，否则返回给用户看的原因。
typedef AiProofreadGate = String? Function();

enum _PauseDecision { stop, currentChapter, wholeBatch }

sealed class _ProofreadResult {}

class _EntryProofread extends _ProofreadResult {
  _EntryProofread(this.entry);
  final AiProofreadEntry entry;
}

class _InterruptedProofread extends _ProofreadResult {}

class _BlockedProofread extends _ProofreadResult {
  _BlockedProofread(this.message);
  final String message;
}

class _LoadedText {
  const _LoadedText(this.text) : error = null;
  const _LoadedText.error(this.error) : text = null;
  final String? text;
  final String? error;
}

/// 整本书逐章跑一遍 AI 阅读的校对链路（与阅读器里「预校对」同一套）。
///
/// 复用 [AiReadingController.requestChapter]：提示词、预算、限速、正式缓存
/// 都只有一处实现，已校对过的章节直接命中缓存，不会重复计费。整批不再预先
/// 确认预算：任何一章触发预算上限都会进入 [AiProofreadPhase.pausedBudget]，
/// 由用户决定停止、只继续本章还是整批继续。
///
/// 每个 [bookId] 只有一个实例（[shared]）：离开页面再回来要能看到原来的
/// 结果和进度，不能因为页面重建就把这批记录丢掉。
class AiBookProofread extends ChangeNotifier {
  AiBookProofread({
    required this.bookId,
    required List<Chapter> chapters,
    required this.loader,
    this.cache,
    AiProofreadRequester? requester,
    AiProofreadCommentLoader? commentLoader,
    AiProofreadCanceller? canceller,
    AiProofreadGate? gateBlocked,
  }) : _sourceChapters = List.unmodifiable(chapters),
       _chapters = List.unmodifiable(chapters),
       _requester = requester ?? _defaultRequest,
       _commentLoader = commentLoader ?? _defaultComments,
       _canceller =
           canceller ??
           ((chapterId) {
             AiReadingController.instance.cancelChapterRequest(
               bookId,
               chapterId,
             );
           }),
       _gateBlocked = gateBlocked ?? (() => _defaultGate(bookId)) {
    _chapterIndex.addEntries([
      for (var i = 0; i < _chapters.length; i++)
        MapEntry(_chapters[i].itemId, i),
    ]);
    _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
      bookId,
      _applyOrder,
    );
    AiRequestForeground.stopEpoch.addListener(_onForegroundStop);
  }

  static Future<AiTaskResult?> _defaultRequest({
    required String bookId,
    required String chapterId,
    required String chapterTitle,
    required ChapterContent content,
    required String? chapterVersion,
    required bool confirmedOverBudget,
    required Future<List<AiReaderComment>> Function() commentsLoader,
    Future<void>? cancelTrigger,
  }) => AiReadingController.instance.requestChapter(
    bookId: bookId,
    chapterId: chapterId,
    chapterTitle: chapterTitle,
    content: content,
    chapterVersion: chapterVersion,
    automatic: false,
    confirmedOverBudget: confirmedOverBudget,
    commentsLoader: commentsLoader,
    cancelTrigger: cancelTrigger,
  );

  /// 每本书的作者账号：判断留言是不是本书作者发的。
  ///
  /// 整本校对会逐章处理，作者账号只取一次；取不到就不标注作者。
  static final Map<String, Future<String>> _bookAuthorIds = {};

  /// 作者账号最多缓存多少本书。
  static const int _bookAuthorIdCacheLimit = 32;

  static Future<String> _bookAuthorIdOf(String bookId) {
    final pending = _bookAuthorIds[bookId];
    if (pending != null) return pending;
    final future = _fetchBookAuthorId(bookId);
    _bookAuthorIds[bookId] = future;
    while (_bookAuthorIds.length > _bookAuthorIdCacheLimit) {
      _bookAuthorIds.remove(_bookAuthorIds.keys.first);
    }
    return future;
  }

  static Future<String> _fetchBookAuthorId(String bookId) async {
    try {
      final detail = await ApiClient.instance.bookDetail(bookId);
      return detail.author.id.trim();
    } catch (_) {
      // 取不到就让本次不标注作者；把这次失败从缓存里去掉，下次还能再试。
      _bookAuthorIds.remove(bookId);
      return '';
    }
  }

  /// 与阅读器单章校对一致：拉本章段评并整理成交给模型的读者留言。
  ///
  /// 与阅读页共用 [AiChapterCommentsCache.shared]：同一章已经拉过的评论
  /// 不会在书级校对里再请求一次。评论只是参考线索，任何一步失败都按没有
  /// 评论继续，不影响正文校对；非番茄书源（插件书、本地导入书等）不请求
  /// 番茄段评接口，直接按无评论处理。
  static Future<List<AiReaderComment>> _defaultComments({
    required String bookId,
    required Chapter chapter,
    required ChapterContent content,
  }) async {
    if (!aiChapterHasFanqieComments(bookId)) {
      return const <AiReaderComment>[];
    }
    try {
      final snapshot = AiChapterSnapshotBuilder.fromContent(
        content,
        chapter.title,
      );
      if (snapshot.paragraphs.isEmpty) return const <AiReaderComment>[];
      final quotes = await AiChapterCommentsCache.shared.load(
        api: ApiClient.instance,
        bookId: bookId,
        itemId: chapter.itemId,
        version: chapter.version,
      );
      if (quotes.isEmpty) return const <AiReaderComment>[];
      return buildAiReaderComments(
        paragraphs: snapshot.paragraphs,
        quotes: quotes,
        upstreamParaIndexMap: aiSnapshotParaIndexMap(content, snapshot),
        bookAuthorId: await _bookAuthorIdOf(bookId),
      );
    } catch (_) {
      return const <AiReaderComment>[];
    }
  }

  static String? _defaultGate(String bookId) {
    final settings = AiReadingController.instance.settings;
    final effective = settings.resolve(bookId);
    if (!effective.enabled) return '本书未开启 AI 阅读';
    if (settings.device.deviceDisabled) return '本机已停用 AI 请求';
    final consentBlocked = settings.device.cloudConsentBlockedReason;
    if (consentBlocked != null) return consentBlocked;
    return null;
  }

  /// 按书保留的共享校对器上限；超出时释放最久未用的空闲实例。
  static const int maxRetainedBooks = 8;

  static AiBookProofread? retained(String bookId) => _byBook[bookId];

  static final _byBook = <String, AiBookProofread>{};
  static final _lastAccess = <String, int>{};
  static int _accessTick = 0;

  /// 取这本书的唯一校对器；没有就建一个。
  static AiBookProofread shared({
    required String bookId,
    String? bookTitle,
    required List<Chapter> chapters,
    required Future<String> Function(Chapter chapter) loader,
    ChapterCache? cache,
  }) {
    final existing = _byBook[bookId];
    final now = ++_accessTick;
    if (existing != null) {
      if (bookTitle != null) existing._bookTitle = bookTitle;
      existing._sourceChapters = List.unmodifiable(chapters);
      existing.loader = loader;
      existing.cache = cache;
      existing._setOrder();
      _lastAccess[bookId] = now;
      return existing;
    }
    _evictIfNeeded();
    final created = AiBookProofread(
      bookId: bookId,
      chapters: chapters,
      loader: loader,
      cache: cache,
    );
    created._bookTitle = bookTitle;
    _byBook[bookId] = created;
    _lastAccess[bookId] = now;
    return created;
  }

  static void _evictIfNeeded() {
    if (_byBook.length < maxRetainedBooks) return;
    String? victim;
    var oldest = 1 << 62;
    for (final entry in _byBook.entries) {
      if (entry.value.isActive) continue;
      final access = _lastAccess[entry.key] ?? 0;
      if (access < oldest) {
        oldest = access;
        victim = entry.key;
      }
    }
    // 所有实例都在运行时允许临时超过上限，等空闲后再在下一次访问清理。
    if (victim == null) return;
    final removed = _byBook.remove(victim);
    _lastAccess.remove(victim);
    removed?.dispose();
  }

  /// 测试用：清空按书缓存的共享校对器，避免用例之间串状态。
  @visibleForTesting
  static void resetShared() {
    final removed = _byBook.values.toList(growable: false);
    _byBook.clear();
    _lastAccess.clear();
    for (final runner in removed) {
      runner.dispose();
    }
  }

  final String bookId;
  // Notification intents carry only the opaque lease ID. Reopen with the
  // original book metadata and let the page apply the current reader order.
  String? _bookTitle;
  String? get bookTitle => _bookTitle;
  List<Chapter> get sourceChapters => _sourceChapters;
  List<Chapter> _sourceChapters;
  List<Chapter> _chapters;
  List<Chapter> get chapters => _chapters;
  late final VoidCallback _unsubscribeOrder;
  Future<void>? _preparation;

  /// 缓存未命中时取正文。
  Future<String> Function(Chapter chapter) loader;
  ChapterCache? cache;

  final AiProofreadRequester _requester;
  final AiProofreadCommentLoader _commentLoader;
  final AiProofreadCanceller _canceller;
  final AiProofreadGate _gateBlocked;

  bool _disposed = false;
  final _entries = <AiProofreadEntry>[];
  final _chapterIndex = <String, int>{};
  List<Chapter> _runTargets = const [];
  int _runCursor = 0;
  AiRequestLease? _notification;
  bool _trackLive = false;
  bool get trackLive => _trackLive;
  void setTrackLive(bool enabled) {
    _trackLive = enabled;
    _publishProgress();
    _notify();
  }

  int _batchFailures = 0;
  int _batchTotal = 0;
  int _doneInRun = 0;
  AiProofreadPhase _phase = AiProofreadPhase.idle;
  bool _halted = false;
  bool _stopRequested = false;
  bool _budgetConfirmed = false;
  String? _currentChapterId;
  String? _currentChapterTitle;
  bool _loadingComments = false;
  String? _pauseMessage;
  String? _pausedChapterId;
  String? _pausedChapterTitle;
  Completer<_PauseDecision>? _pauseDecision;
  Completer<void>? _stopSignal;

  List<AiProofreadEntry> get entries {
    final ordered = _entries.toList();
    ordered.sort((a, b) {
      final ai = _chapterIndex[a.chapterId] ?? (1 << 30);
      final bi = _chapterIndex[b.chapterId] ?? (1 << 30);
      if (ai != bi) return ai.compareTo(bi);
      return a.chapterId.compareTo(b.chapterId);
    });
    return List.unmodifiable(ordered);
  }

  int get done => _doneInRun;
  int get total => _batchTotal;
  double get fraction => total == 0 ? 0 : (_doneInRun / total).clamp(0, 1);

  AiProofreadPhase get phase => _phase;

  /// 有正在进行的批次（含等待预算确认、暂停和停止收尾）。
  bool get isActive =>
      _phase == AiProofreadPhase.running ||
      _phase == AiProofreadPhase.stopping ||
      _phase == AiProofreadPhase.pausedBudget ||
      _phase == AiProofreadPhase.pausedBlocked;

  bool get running => _phase == AiProofreadPhase.running;
  bool get stopping => _phase == AiProofreadPhase.stopping;
  bool get pausedBudget => _phase == AiProofreadPhase.pausedBudget;
  bool get pausedBlocked => _phase == AiProofreadPhase.pausedBlocked;

  /// 本批次是被停止（页面停止或系统通知停止）结束的。
  bool get halted => _halted;

  String? get pauseMessage => _pauseMessage;
  String? get pausedChapterId => _pausedChapterId;
  String? get pausedChapterTitle => _pausedChapterTitle;
  String? get currentChapterId => _currentChapterId;
  String? get currentChapterTitle => _currentChapterTitle;

  /// 当前章正在加载读者留言（页面用来说“正在加载读者留言…”）。
  bool get loadingComments => _loadingComments;

  /// 本批次已被用户明确选择忽略预算限制继续。
  bool get budgetOverridden => _budgetConfirmed;

  /// 开始前/运行前的整体闸门原因，null 表示可以请求。
  String? get gateBlockedMessage => _gateBlocked();

  /// 已出结果（去重后）的唯一章节数。
  int get processedCount => _entries.length;

  int get passed => _count(AiProofreadOutcome.passed);
  int get failed => _count(AiProofreadOutcome.failed);
  int get skipped => _count(AiProofreadOutcome.skipped);

  int _count(AiProofreadOutcome outcome) =>
      _entries.where((entry) => entry.outcome == outcome).length;

  Future<void> prepare() => _preparation ??= _prepare();

  Future<void> _prepare() async {
    try {
      await ReaderChapterOrder.instance.load();
      _setOrder();
    } catch (_) {
      _preparation = null;
      rethrow;
    }
  }

  void _setOrder() {
    _chapters = ReaderChapterOrder.instance.chapters(bookId, _sourceChapters);
    _chapterIndex
      ..clear()
      ..addEntries([
        for (var i = 0; i < _chapters.length; i++)
          MapEntry(_chapters[i].itemId, i),
      ]);
  }

  Future<void> _applyOrder() async {
    _setOrder();
    _notify();
  }

  void _upsertEntry(AiProofreadEntry entry) {
    _entries.removeWhere((existing) => existing.chapterId == entry.chapterId);
    _entries.add(entry);
  }

  /// 剩余要校对的章节：按目录顺序取还没有任何结果记录的章节；正在进行的
  /// 批次仍从游标处算起，但跳过已经有结果（例如重启后恢复出来的）章节。
  List<Chapter> _remainingTargets() {
    final seen = _entries.map((entry) => entry.chapterId).toSet();
    if (_runTargets.isNotEmpty) {
      if (_runCursor >= _runTargets.length) return const [];
      return [
        for (var i = _runCursor; i < _runTargets.length; i++)
          if (!seen.contains(_runTargets[i].itemId)) _runTargets[i],
      ];
    }
    return [
      for (final chapter in _chapters)
        if (!seen.contains(chapter.itemId)) chapter,
    ];
  }

  int get remainingCount => _remainingTargets().length;

  String? get nextChapterId {
    final remaining = _remainingTargets();
    return remaining.isEmpty ? null : remaining.first.itemId;
  }

  /// 停止/暂停后是否存在可以接着校对的章节。
  bool get canContinue {
    if (isActive) return false;
    if (_runTargets.isNotEmpty && _runCursor >= _runTargets.length) {
      return false;
    }
    final remaining = _remainingTargets();
    if (remaining.isEmpty) return false;
    return _entries.isNotEmpty || _halted || _runTargets.isNotEmpty;
  }

  /// 把已有的正式校对结果补进结果列表（应用重启后恢复展示与“继续校对”）。
  void restoreCached(Set<String> cachedChapterIds) {
    if (isActive || _entries.isNotEmpty || cachedChapterIds.isEmpty) return;
    var changed = false;
    for (final chapter in _chapters) {
      if (!cachedChapterIds.contains(chapter.itemId)) continue;
      _entries.add(
        AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.passed,
          message: '已校过（缓存）',
          fromCache: true,
        ),
      );
      changed = true;
    }
    if (changed) _notify();
  }

  /// 把上次失败的章节补进结果列表，重启后仍能看见并单独重试。
  void restoreFailed(Map<String, String?> failedErrors) {
    if (isActive || failedErrors.isEmpty) return;
    final seen = _entries.map((entry) => entry.chapterId).toSet();
    var changed = false;
    for (final chapter in _chapters) {
      if (seen.contains(chapter.itemId)) continue;
      if (!failedErrors.containsKey(chapter.itemId)) continue;
      final code = failedErrors[chapter.itemId];
      final friendly = aiProofreadFriendlyError(code);
      _entries.add(
        AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.failed,
          message: friendly == null ? '上次校对失败' : '上次校对失败：$friendly',
          errorCode: (code ?? '').trim().isEmpty ? null : code,
        ),
      );
      changed = true;
    }
    if (changed) _notify();
  }

  void _clearPauseFields() {
    _pauseMessage = null;
    _pausedChapterId = null;
    _pausedChapterTitle = null;
    _pauseDecision = null;
  }

  void _finishRun({required bool halted}) {
    _endNotification(
      halted
          ? '已停止'
          : _batchFailures == 0
          ? '处理完成'
          : '处理完成，$_batchFailures 章失败',
    );
    _phase = AiProofreadPhase.finished;
    _halted = halted;
    _stopRequested = false;
    _currentChapterId = null;
    _currentChapterTitle = null;
    _loadingComments = false;
    _stopSignal = null;
    _clearPauseFields();
    _notify();
  }

  void _enterPausedBlocked(String message) {
    _endNotification('校对已暂停');
    _phase = AiProofreadPhase.pausedBlocked;
    _halted = false;
    _currentChapterId = null;
    _currentChapterTitle = null;
    _pauseMessage = message;
    _pausedChapterId = null;
    _pausedChapterTitle = null;
    _notify();
  }

  /// 顺序校对整本；[startIndex] / [startChapterId] 用于「从当前章节开始」。
  ///
  /// 整批不再预确认预算：超预算时暂停并等待 [continueCurrentChapter] /
  /// [continueWholeBatch] / [stop]。
  Future<void> start({
    bool confirmedOverBudget = false,
    int startIndex = 0,
    String? startChapterId,
  }) async {
    if (isActive) return;
    _halted = false;
    _stopRequested = false;
    _clearPauseFields();
    _phase = AiProofreadPhase.running;
    _notify();
    try {
      await prepare();
      if (_stopRequested) {
        _finishRun(halted: true);
        return;
      }
      final identityIndex = startChapterId == null
          ? -1
          : chapters.indexWhere((chapter) => chapter.itemId == startChapterId);
      if (startChapterId != null && identityIndex < 0) {
        throw StateError('起始章节已不在目录，请重新选择');
      }
      final first = identityIndex >= 0
          ? identityIndex
          : startIndex.clamp(0, chapters.length);
      _entries.clear();
      await _beginTargets(
        chapters.skip(first).toList(growable: false),
        confirmedOverBudget: confirmedOverBudget,
      );
    } catch (_) {
      _finishRun(halted: false);
      rethrow;
    }
  }

  /// 继续上次被停止/暂停后剩余的章节，保留已经拿到的结果。
  Future<void> continueRun() async {
    if (isActive) return;
    final targets = _remainingTargets();
    if (targets.isEmpty) return;
    _halted = false;
    _stopRequested = false;
    _clearPauseFields();
    await _beginTargets(targets);
  }

  /// 只重试失败的章节；其它结果保持不变。
  Future<void> retryFailed() async {
    if (isActive) return;
    final failedIds = {
      for (final entry in _entries)
        if (entry.outcome == AiProofreadOutcome.failed) entry.chapterId,
    };
    if (failedIds.isEmpty) return;
    final targets = [
      for (final chapter in _chapters)
        if (failedIds.contains(chapter.itemId)) chapter,
    ];
    if (targets.isEmpty) return;
    _entries.removeWhere((entry) => failedIds.contains(entry.chapterId));
    _halted = false;
    _stopRequested = false;
    _clearPauseFields();
    await _beginTargets(targets);
  }

  /// 单独重新校对一章。
  Future<void> retryOne(String chapterId) async {
    if (isActive) return;
    Chapter? target;
    for (final chapter in _chapters) {
      if (chapter.itemId == chapterId) {
        target = chapter;
        break;
      }
    }
    if (target == null) return;
    _entries.removeWhere((entry) => entry.chapterId == chapterId);
    _halted = false;
    _stopRequested = false;
    _clearPauseFields();
    await _beginTargets([target]);
  }

  Future<void> _beginTargets(
    List<Chapter> targets, {
    bool confirmedOverBudget = false,
  }) async {
    _phase = AiProofreadPhase.running;
    _budgetConfirmed = confirmedOverBudget;
    _runTargets = List.unmodifiable(targets);
    _runCursor = 0;
    _batchFailures = 0;
    _batchTotal = targets.length;
    _doneInRun = 0;
    _currentChapterId = null;
    _currentChapterTitle = null;
    _stopSignal = null;
    _notify();
    await _runLoop();
  }

  Future<void> _openNotification() async {
    if (_disposed ||
        !running ||
        _gateBlocked() != null ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final lease = await AiRequestForeground.acquire(
        title: 'AI 全本校对',
        bookId: bookId,
        batch: true,
      );
      if (_disposed || !running) {
        lease.finish('已停止');
        await lease.release();
        return;
      }
      unawaited(AiRequestForeground.ensureNotificationPermission());
      _notification = lease;
      _publishProgress();
    } on AiNetworkException {
      // Individual network calls still require their own foreground handshake.
      // Cached chapters can be processed without the batch notification.
    }
  }

  void _publishProgress() {
    _notification?.update(
      stopping
          ? '正在停止…'
          : _doneInRun == _batchTotal
          ? '正在汇总…'
          : '正在校对…',
      completed: _doneInRun,
      total: _batchTotal,
      live: _trackLive && running && _doneInRun < _batchTotal,
    );
  }

  void _endNotification(String message) {
    final lease = _notification;
    _notification = null;
    if (lease == null) return;
    lease.finish(message);
    unawaited(lease.release());
  }

  Future<void> _runLoop() async {
    try {
      await _openNotification();
      await _processTargets();
    } catch (_) {
      _endNotification('校对中断');
      rethrow;
    }
  }

  Future<void> _processTargets() async {
    while (true) {
      if (_stopRequested) {
        _finishRun(halted: true);
        return;
      }
      if (_runCursor >= _runTargets.length) {
        _finishRun(halted: false);
        return;
      }
      final blocked = _gateBlocked();
      if (blocked != null) {
        _enterPausedBlocked(blocked);
        return;
      }
      final chapter = _runTargets[_runCursor];
      _currentChapterId = chapter.itemId;
      _currentChapterTitle = chapter.title;
      _notify();
      final result = await _proofread(chapter);
      switch (result) {
        case _BlockedProofread(:final message):
          _enterPausedBlocked(message);
          return;
        case _InterruptedProofread():
          _finishRun(halted: true);
          return;
        case _EntryProofread(:final entry):
          _upsertEntry(entry);
          _runCursor += 1;
          _doneInRun += 1;
          if (entry.outcome == AiProofreadOutcome.failed) _batchFailures++;
          _publishProgress();
          _currentChapterId = null;
          _currentChapterTitle = null;
          _notify();
      }
    }
  }

  void _onForegroundStop() {
    if (!isActive) return;
    stop();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _endNotification('已停止');
    AiRequestForeground.stopEpoch.removeListener(_onForegroundStop);
    _unsubscribeOrder();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 停止：立即取消当前章的正文加载或请求，不等模型返回。
  void stop() {
    if (!isActive) return;
    if (_phase == AiProofreadPhase.pausedBlocked) {
      _finishRun(halted: true);
      return;
    }
    _stopRequested = true;
    _phase = AiProofreadPhase.stopping;
    _publishProgress();
    final current = _currentChapterId;
    if (current != null) _canceller(current);
    final stop = _stopSignal;
    if (stop != null && !stop.isCompleted) stop.complete();
    final pause = _pauseDecision;
    if (pause != null && !pause.isCompleted) {
      pause.complete(_PauseDecision.stop);
    }
    _notify();
  }

  /// 预算暂停后：只允许当前这一章超预算继续，后续章节仍会再次询问。
  void continueCurrentChapter() {
    if (_phase != AiProofreadPhase.pausedBudget) return;
    final pause = _pauseDecision;
    if (pause != null && !pause.isCompleted) {
      pause.complete(_PauseDecision.currentChapter);
    }
  }

  /// 预算暂停后：本批次剩余章节都不再询问预算（页面会显示已忽略预算标记）。
  void continueWholeBatch() {
    if (_phase != AiProofreadPhase.pausedBudget) return;
    final pause = _pauseDecision;
    if (pause != null && !pause.isCompleted) {
      pause.complete(_PauseDecision.wholeBatch);
    }
  }

  /// 运行中被关闭 AI / 撤回同意 / 停用本机后，设置恢复时继续当前批次。
  Future<bool> resumeAfterBlocked() async {
    if (_phase != AiProofreadPhase.pausedBlocked) return false;
    final blocked = _gateBlocked();
    if (blocked != null) {
      _pauseMessage = blocked;
      _notify();
      return false;
    }
    _phase = AiProofreadPhase.running;
    _stopRequested = false;
    _pauseMessage = null;
    _notify();
    unawaited(_runLoop());
    return true;
  }

  Future<_ProofreadResult> _proofread(Chapter chapter) async {
    var confirmedThisChapter = false;
    // 本章已加载的读者留言：预算确认后重试同一章时直接复用，不重复请求。
    List<AiReaderComment>? loadedComments;
    while (true) {
      if (_stopRequested) return _InterruptedProofread();
      final gate = _gateBlocked();
      if (gate != null) return _BlockedProofread(gate);
      final loaded = await _loadTextWithStop(chapter);
      if (loaded == null || _stopRequested) return _InterruptedProofread();
      if (loaded.error != null) {
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.failed,
            message: '正文读取失败：${loaded.error}',
          ),
        );
      }
      final text = loaded.text ?? '';
      if (text.trim().isEmpty) {
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.skipped,
            message: '正文为空，已跳过',
          ),
        );
      }
      final ChapterContent content;
      try {
        content = ChapterContent.isStructuredCache(text)
            ? ChapterContent.fromCacheText(text)
            : parseChapterContent(text);
      } catch (_) {
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.failed,
            message: '正文无法解析',
          ),
        );
      }
      // 读正文期间可能刚好关闭 AI 或撤回授权，别再为这一章拉评论。
      final gateBeforeComments = _gateBlocked();
      if (gateBeforeComments != null) {
        return _BlockedProofread(gateBeforeComments);
      }
      // 评论由 coordinator 在真正要发请求时才调用：正式缓存命中、预算门拦截
      // 或授权失效时都不会拉段评。预算确认后的继续复用已加载的结果。
      Future<List<AiReaderComment>> loadComments() async {
        final cached = loadedComments;
        if (cached != null) return cached;
        _loadingComments = true;
        _notify();
        try {
          final comments = await _loadCommentsWithStop(chapter, content);
          if (comments == null || _stopRequested) {
            throw const AiRequestCancelled();
          }
          loadedComments = comments;
          return comments;
        } finally {
          if (_loadingComments) {
            _loadingComments = false;
            _notify();
          }
        }
      }

      AiTaskResult? result;
      try {
        result = await _requestWithStop(
          chapter,
          content,
          commentsLoader: loadComments,
          confirmedOverBudget: _budgetConfirmed || confirmedThisChapter,
        );
      } catch (error) {
        if (_stopRequested) return _InterruptedProofread();
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.failed,
            message: '请求失败：$error',
          ),
        );
      }
      if (_stopRequested) return _InterruptedProofread();
      if (result == null) {
        final blocked = _gateBlocked();
        if (blocked != null) return _BlockedProofread(blocked);
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.skipped,
            message: 'AI 未启用或该章不可校对，已跳过',
          ),
        );
      }
      // 系统通知里的“停止”或其它调用方取消了本章请求：结束整个批次，
      // 不能只记一章失败然后继续请求下一章。
      if (result.errorCodes.contains('REQUEST_ABORTED')) {
        return _InterruptedProofread();
      }
      if (result.needsBudgetConfirmation) {
        final decision = await _pauseForBudget(
          chapter,
          result.budgetMessage ?? '本次请求将超出预算',
        );
        if (decision == _PauseDecision.stop || _stopRequested) {
          return _InterruptedProofread();
        }
        if (decision == _PauseDecision.wholeBatch) _budgetConfirmed = true;
        confirmedThisChapter = true;
        continue;
      }
      if (!result.ok) {
        final blocked = _gateBlocked();
        if (blocked != null) return _BlockedProofread(blocked);
        final code = result.errorCodes.isEmpty ? null : result.errorCodes.first;
        final friendly = aiProofreadFriendlyError(code);
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.failed,
            message: friendly ?? result.error ?? '校对未通过',
            errorCode: code,
          ),
        );
      }
      final validation = result.validation;
      if (validation != null && !validation.valid) {
        final codes = validation.errors
            .map((issue) => issue.code)
            .where((code) => code.isNotEmpty)
            .toSet()
            .join('、');
        return _EntryProofread(
          AiProofreadEntry(
            chapterId: chapter.itemId,
            title: chapter.title,
            outcome: AiProofreadOutcome.failed,
            message: codes.isEmpty ? '校对未通过' : '校对未通过：$codes',
            errorCode: codes.isEmpty ? null : codes,
          ),
        );
      }
      return _EntryProofread(
        AiProofreadEntry(
          chapterId: chapter.itemId,
          title: chapter.title,
          outcome: AiProofreadOutcome.passed,
          fromCache: result.fromCache,
        ),
      );
    }
  }

  Future<_PauseDecision> _pauseForBudget(
    Chapter chapter,
    String message,
  ) async {
    _endNotification('等待确认预算');
    _phase = AiProofreadPhase.pausedBudget;
    _pauseMessage = message;
    _pausedChapterId = chapter.itemId;
    _pausedChapterTitle = chapter.title;
    final pause = Completer<_PauseDecision>();
    _pauseDecision = pause;
    _notify();
    final decision = await pause.future;
    if (identical(_pauseDecision, pause)) _pauseDecision = null;
    _pauseMessage = null;
    _pausedChapterId = null;
    _pausedChapterTitle = null;
    if (decision != _PauseDecision.stop && !_stopRequested) {
      _phase = AiProofreadPhase.running;
      await _openNotification();
    }
    _notify();
    return decision;
  }

  Future<_LoadedText?> _loadTextWithStop(Chapter chapter) async {
    if (_stopRequested) return null;
    final stop = Completer<void>();
    _stopSignal = stop;
    try {
      final load = Completer<_LoadedText>();
      unawaited(
        _loadText(chapter).then(
          (text) {
            if (!load.isCompleted) load.complete(_LoadedText(text));
          },
          onError: (Object error, StackTrace stack) {
            if (!load.isCompleted) load.complete(_LoadedText.error('$error'));
          },
        ),
      );
      final result = await Future.any<_LoadedText?>([
        load.future,
        stop.future.then((_) => null),
      ]);
      return result;
    } finally {
      if (identical(_stopSignal, stop)) _stopSignal = null;
    }
  }

  Future<List<AiReaderComment>> _loadComments(
    Chapter chapter,
    ChapterContent content,
  ) async {
    try {
      return await _commentLoader(
        bookId: bookId,
        chapter: chapter,
        content: content,
      );
    } catch (_) {
      return const <AiReaderComment>[];
    }
  }

  Future<List<AiReaderComment>?> _loadCommentsWithStop(
    Chapter chapter,
    ChapterContent content,
  ) async {
    if (_stopRequested) return null;
    // 已经在请求的停止信号里（coordinator 回调 commentsLoader）：复用同一个
    // 信号，避免嵌套覆盖导致外层停止失效。
    final active = _stopSignal;
    if (active != null) {
      return _raceWithStop(active, _loadComments(chapter, content));
    }
    final stop = Completer<void>();
    _stopSignal = stop;
    try {
      return await _raceWithStop(stop, _loadComments(chapter, content));
    } finally {
      if (identical(_stopSignal, stop)) _stopSignal = null;
    }
  }

  /// 等待 [work] 完成并响应 [stop] 信号；被停止时返回 null。
  Future<T?> _raceWithStop<T>(Completer<void> stop, Future<T> work) {
    final load = Completer<T>();
    unawaited(
      work.then(
        (value) {
          if (!load.isCompleted) load.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!load.isCompleted) load.completeError(error, stack);
        },
      ),
    );
    return Future.any<T?>([load.future, stop.future.then((_) => null)]);
  }

  Future<AiTaskResult?> _requestWithStop(
    Chapter chapter,
    ChapterContent content, {
    required Future<List<AiReaderComment>> Function() commentsLoader,
    required bool confirmedOverBudget,
  }) async {
    if (_stopRequested) return null;
    final stop = Completer<void>();
    _stopSignal = stop;
    try {
      final request = Completer<AiTaskResult?>();
      _requester(
        bookId: bookId,
        chapterId: chapter.itemId,
        chapterTitle: chapter.title,
        content: content,
        chapterVersion: chapter.version,
        confirmedOverBudget: confirmedOverBudget,
        commentsLoader: commentsLoader,
        cancelTrigger: stop.future,
      ).then(
        (value) {
          if (!request.isCompleted) request.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!request.isCompleted) request.completeError(error, stack);
        },
      );
      unawaited(
        stop.future.then((_) {
          if (!request.isCompleted) request.complete(null);
        }),
      );
      return await request.future;
    } finally {
      if (identical(_stopSignal, stop)) _stopSignal = null;
    }
  }

  Future<String> _loadText(Chapter chapter) async {
    final cached = await cache?.read(bookId: bookId, chapterId: chapter.itemId);
    if (cached != null && cached.isNotEmpty) return cached;
    return loader(chapter);
  }
}
