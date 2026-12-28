part of '../reader_page.dart';

/// State storage for [ReaderPage]: chapter text, paging layout, selection,
/// listening and device state.
mixin _ReaderPageFields on State<ReaderPage> {
  var _joinedKey = GlobalKey<ReaderJoinedScrollState>();
  late int _index;
  late List<Chapter> _sourceChapters;
  late List<Chapter> _chapters;
  bool _isLocalTxtBook = false;
  int _chapterOrderRevision = 0;
  VoidCallback? _unsubscribeChapterOrder;
  Future<Set<String>>? _tocCachedIdsFuture;
  Future<List<AiChapterCheckStatus>>? _tocAiStatusesFuture;
  final _tocWordCounts = <String, int>{};
  final ScrollController _scrollController = ScrollController();
  Timer? _saveTimer;
  // 小米公平运行内存 KILL 广播的刷盘注销函数：dispose 时注销，避免 KILL
  // 到达时调用已 dispose 页面的保存。
  VoidCallback? _unregisterFairMemoryFlush;

  /// 滚动模式下拖过边界的累计量：超过阈值才触发连续阅读跨章，避免轻微
  /// 回弹误触（与分页视图的 32px 边界阈值一致）。带符号：拖过底部为正，
  /// 拖过顶部为负；同一拖拽内反向会抵消累计量。
  double _scrollOverscroll = 0;

  /// In-flight chapter fetches keyed by chapter id: prefetching a neighbour or
  /// refreshing a cached chapter must not cancel the chapter being read.
  final ChapterRequestTracker _chapterRequestHandles = ChapterRequestTracker();

  String _content = '';
  ChapterContent _chapterContent = ChapterContent(blocks: const []);
  TextReplacementResult? _replacement;
  AiChapterView? _aiView;
  int _aiRevision = -1;
  int _readerSceneRevision = 0;
  int _layoutSceneRevision = -1;
  bool _aiChangeRunning = false;
  bool _aiChangeQueued = false;
  bool _aiTemporaryOriginal = false;
  int? _aiPreviewSourceStart;
  int? _aiPreviewSourceEnd;
  String? _aiAutoRequestedKey;
  final _aiPrefetchScheduled = <String>{};
  Timer? _aiRefreshTimer;
  Timer? _aiDeferTimer;
  Timer? _joinedAiRefreshTimer;
  bool _aiDeferredForListening = false;
  TextReplacementCancellation? _replacementCancellation;
  int _replacementGeneration = 0;

  ChapterIdeas _ideas = ChapterIdeas.empty;
  final _ideasCache = <String, ({String version, ChapterIdeas ideas})>{};

  /// Per-book comment switch cached from `comment/user_config/get`: one call
  /// per book, and a failed call must keep the entry points visible.
  String? _commentConfigBookId;
  bool _commentConfigShow = true;

  /// 已拉到的读者评论正文：校对请求与面板共用同一份，不重复请求。
  /// 版本 / 段落上限 / 空结果不入缓存的约定见 [AiChapterCommentsCache]。
  /// 使用进程内共享实例，书级校对与阅读页也不重复请求段评接口。
  final _aiCommentsCache = AiChapterCommentsCache.shared;
  final _underlineCache =
      <
        String,
        ({
          int revision,
          String version,
          Set<int> ids,
          Map<int, int> paragraphColors,
          List<ReaderRangeUnderline> ranges,
        })
      >{};
  int _underlineLoadGeneration = 0;
  ReaderUnderlineStore? _listenedUnderlineStore;

  /// Decorations that arrived while a chapter-boundary animation was on
  /// screen. Applying them re-measures the whole layout and would swallow the
  /// animation, so they wait for `_onChapterTurnCompleted`.
  ChapterIdeas? _pendingTurnIdeas;
  ({
    Set<int> ids,
    Map<int, int> paragraphColors,
    List<ReaderRangeUnderline> ranges,
  })?
  _pendingTurnUnderlines;

  /// Layouts measured ahead of time (in slices) for neighbouring chapters.
  final _preparedLayouts = <String, _PreparedChapterLayout>{};
  _PreparedLayoutJob? _preparedLayoutJob;

  /// Foreground chapter measurement spread over frames after a chapter switch
  /// or an input change that cannot reuse the previous layout.
  _PreparedLayoutJob? _foregroundLayoutJob;
  bool _foregroundLayoutPumpScheduled = false;

  /// Chapters still waiting for a sliced pre-build, nearest first.
  final _layoutPrebuildQueue = <Chapter>[];
  bool _prebuildStarting = false;
  bool _preparedLayoutPumpScheduled = false;

  /// Parsed chapter bodies for the current and neighbouring chapters, so the
  /// chapter switch does not parse the same text again.
  final _preparedContents = <String, ({String text, ChapterContent content})>{};

  /// True after entering a chapter backwards. Keeps the chapter end pinned
  /// while late idea/underline data changes the page count.
  bool _keepChapterEndAnchor = false;
  bool _loading = true;
  bool _progressReady = false;
  bool _initialListenHandled = false;
  double _lastPosition = 0;
  double _lastMaxScroll = 0;
  String? _error;
  ReaderPreferences _preferences = const ReaderPreferences();
  ReaderMenuSettings _menuSettings = const ReaderMenuSettings();
  bool _narrationParagraphJumping = false;
  bool _isEpub = false;
  ReaderEpubDocument? _epubDocument;
  ReaderConfigValues _epubFeatures = const ReaderConfigValues();
  final _epubController = ReaderEpubController();
  ReaderEpubPosition? _epubPosition;
  String? _epubPositionChapterId;
  ReaderChapterLayout? _epubProjectionLayout;
  final _epubRuleRanges =
      Expando<({Record key, List<Map<String, dynamic>> ranges})>();
  String _epubWindowShape = '';
  Future<_ReaderEpubPreparedWindow>? _epubWindowFuture;
  _ReaderEpubPreparedWindow? _epubPreparedWindow;
  final _epubPreparedChapters = <int, _ReaderEpubPreparedChapter>{};
  int _epubContentRevision = 0;
  int _epubWindowGeneration = 0;
  Size _epubViewport = Size.zero;
  bool _epubGesture = false;
  String? _epubRenderError;
  String _bookAuthor = '';
  Timer? _keepLightTimer;
  String? _titleFontFamily;
  ReaderThemePreset _dayTheme = ReaderThemePreset.light;
  final ValueNotifier<bool> _controlsVisibility = ValueNotifier(false);
  bool get _controlsVisible => _controlsVisibility.value;
  late final AnimationController _chrome;
  bool _ambientReduceReaderMotion = false;
  bool _settingsPreviewActive = false;
  int? _settingsPreviewSourceOffset;
  int _settingsPreviewRevision = 0;
  int _readerNavigationGeneration = 0;
  Future<void>? _bookmarkNavigationTask;
  bool _progressPreviewActive = false;
  bool _readerPanelOpen = false;
  bool _poppingRoute = false;
  bool _leavingForChildRoute = false;
  bool _findSheetOpen = false;
  ReaderFindPanelSelection? _chapterFindSession;
  ReaderFullSearchPanelSelection? _bookFindSession;
  ReaderTextSelection? _searchHighlight;
  int _searchNavigationGeneration = 0;
  final Object _desktopShellOwner = Object();
  final _desktopHover = ValueNotifier<bool>(false);
  bool _desktopListeningMenuOpen = false;
  ({bool fullscreen, bool controls})? _desktopImmersion;
  Timer? _desktopExitHint;
  Timer? _desktopFontHint;
  ({int generation, int source})? _desktopFontAnchor;
  Offset? _desktopPointer;
  bool get _desktopImmersive => _desktopImmersion != null;
  _DesktopComments? _desktopComments;
  final _desktopCommentMemory =
      <(String, String, int?, int), ReaderIdeasMemory>{};
  final _desktopBack = <_DesktopAnchor>[];
  final _desktopForward = <_DesktopAnchor>[];
  Timer? _desktopReturnTimer;
  bool _desktopRestoring = false;
  bool _canDockDesktopComments = false;
  bool _desktopDirectoryDocked = false;
  bool _canDockDesktopDirectory = false;
  int? _desktopSeek;
  final FocusNode _desktopFocusNode = FocusNode(debugLabel: 'reader-desktop');
  bool _desktopCanToggleSidebar = false;
  bool _desktopCanToggleFullscreen = false;
  bool _desktopCanToggleMiniWindow = false;
  double? _pendingChapterPreview;
  bool _chapterPreviewScheduled = false;
  int? _previewLoadGeneration;
  double? _chapterPreviewFraction;
  int? _pagePreviewIndex;
  int? _pagePreviewStartPage;
  ReaderTextSelection? _locationHighlight;
  String _readerSearchQuery = '';
  ReaderSearchOptions _readerSearchOptions = const ReaderSearchOptions();
  Timer? _locationHighlightTimer;
  ReaderVideoMatch? _videoMatch;
  BackendRequest? _videoMatchRequest;
  BackendRequest? _videoOpenRequest;
  bool get _openingVideo => _videoOpenRequest != null;
  DateTime? _videoMatchAttempt;
  AudioToneSet? _readerTones;
  BackendRequest? _readerTonesRequest;
  DateTime? _readerTonesAttempt;

  final _autoReadProgress = ValueNotifier<double>(0);
  final _autoReadPanelRoutes = <TransitionRoute<dynamic>>{};
  ModalRoute<dynamic>? _autoReadSheetRoute;
  bool _autoReadCommitting = false;
  bool _autoReadResumeAfterGesture = false;
  bool _autoReadGestureCheckScheduled = false;
  int _autoReadManualTurns = 0;
  final _autoReadPointers = <int>{};
  int _autoReadRevision = 0;
  int? _autoReadNextIndex;
  ReaderChapterLayout? _autoReadNextLayout;
  Future<void>? _autoReadNextRequest;

  /// 听书跟随翻页: the audio page is narrating this chapter, so land on the
  /// page holding the estimated playback position. Instant jumps — the
  /// narration keeps moving and an animated chase would always lag.
  ///
  /// 用户接管闩锁：手动翻页后短时间内不跟随。
  ///
  /// 官方对普通翻页的处理见 `AudioSyncReaderController.java:1242-1295`
  /// （`handlePlayWhenPageChange`）：置 `C=true`、暂停播放并亮出「原进度 /
  /// 从本页听」。跟随并不会自己恢复，直到用户点「原进度」（`K()`，:768）。
  /// 这里同样在 [_pauseListenFollow] 里直接关掉跟随；闩锁只是兜住「又在
  /// 15 秒内被重新打开」的路径，恢复播放时由 [_onListeningTick] 清掉。
  DateTime _listenFollowPausedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 朗读句高亮：与跟随翻页独立同步，跟随关闭时高亮仍可显示；切章、关闭
  /// 或未在读本章时清空。暂停保留（官方暂停时朗读标记仍在正文上）。
  (int, int)? _narrationRange;

  /// 双击跳读是否可用：正在听这本书就行，本章或别的章都可以（跨章跳）。
  ///
  /// 单独存一份是因为它得跟着会话变，而高亮没变化时不会触发重建。
  bool _doubleTapArmed = false;

  /// 上一拍这本书是否在播。用来识别「暂停后继续播放」：官方
  /// `AudioSyncReaderController.java:381` `onPlayResume` 会立刻恢复跟随，
  /// 不受手动翻页那 15 秒闩锁影响。
  bool _listenWasPlaying = false;

  /// 「正文字符位置 ↔ 音频时间」对照表，句高亮 / 跟随翻页 / 双击跳读共用。
  ///
  /// 排版（换字号、换分页方式）或字幕轨换了才重建；两者都用 identical 判断，
  /// 日常 tick 不会重建。
  CueIndex _cueIndex = CueIndex.empty;
  Object? _cueIndexLayout;
  SubtitleTrack? _cueIndexTrack;

  /// 非当前播放章的字幕轨，键 = 章节 id。
  ///
  /// 会话里只存在正在播那一章的轨。停在别的章时双击跳读要先有本章字幕，
  /// 所以按章补取一次留着，翻回来不用再请求。
  final _cueTracks = <String, SubtitleTrack>{};

  /// 正在补取的字幕请求，键 = 章节 id。双击连点时不重复发请求。
  final _cueTrackRequests = <String, Future<SubtitleTrack>>{};

  int _loadGeneration = 0;
  int _chapterPrefetchGeneration = 0;
  // Legado-style reading time: deltas are settled at scroll stops, chapter
  // switches and dispose, so no background timer is needed.
  DateTime _readStart = DateTime.now();
  bool _sessionActive = false;
  bool _appActive = true;
  // A focused system window can make the reader inactive while still visible.
  // Keep its native window session until hidden/paused/detached, not focus loss.
  bool _deviceActive = true;
  bool _routeCurrent = false;
  ({bool enabled, bool showStatusBar, bool showNavigationBar})?
  _lastSystemBarsRequest;
  bool _changingChapter = false;
  Completer<void>? _chapterNavigationCompletion;

  int _einkPageCounter = 0;

  /// 墨水屏软件白闪显隐：[EinkRefreshService] 在厂商接口不可用时发请求，
  /// 这里盖一张全屏白帧再撤掉，迫使 EPD 控制器做一次全量刷新。
  bool _einkFlashVisible = false;
  Timer? _einkFlashTimer;

  /// 滚动模式下的墨水屏刷新累积：滚动没有“翻页”计数，改按滚动距离累积，
  /// 每滚够约 3 屏刷一次，避免滚动模式残影只增不减。
  double _einkScrollDistance = 0;
  double _einkLastScrollOffset = 0;

  Timer? _einkScrollSettleTimer;
  int _einkScrollTurnsInFlight = 0;
  EinkRefreshMode? _requestedEinkRefreshMode;
  bool _einkRefreshScheduled = false;

  /// 上一次已触发过切章刷新的章节 id：首章打开不闪，只有切章才刷。
  String? _lastEinkRefreshChapterId;

  /// Chapter-boundary transition handed to [ReaderPagedView]; see
  /// [ReaderChapterTurn]. Set by [_next] / [_prev] and cleared once the slide
  /// finishes, or when the chapter fails to load.
  // Note: .agents/notes/implemented/bug-fix/2026-10-15-reader-chapter-turn-animation.md
  ReaderChapterTurn? _chapterTurnRequest;

  /// Set while 从本段听 is waiting on a timeline fetch, so a repeated long-press
  /// cannot stack a second listening page (and a second player) on top.
  bool _openingListening = false;
  final LinkedHashMap<String, String> _chapterCache = LinkedHashMap();
  final Map<String, Future<_LoadedChapter>> _chapterRequests = {};
  final Map<String, int> _chapterCacheRevisions = {};
  final Map<String, Future<void>> _chapterRefreshes = {};
  final Set<String> _manualChapterRefreshes = {};
  Future<void>? _catalogFuture;
  ChapterCacheWriteToken? _catalogWriteToken;
  late final ReaderHistory _history = ReaderHistory(_readerStore);
  late final ReaderDevice _device = widget.readerDevice ?? ReaderDevice();
  late final Future<void> _preferencesFuture;
  StreamSubscription<ReaderDeviceStatus>? _deviceSubscription;
  ReaderDeviceStatus _deviceStatus = ReaderDeviceStatus(time: DateTime.now());
  bool _deviceAvailable = false;
  bool _preferencesReady = false;
  bool _preferencesDirty = false;
  int _deviceGeneration = 0;
  int _brightnessGeneration = 0;
  int _fontGeneration = 0;
  String? _fontFamily;
  final _readingBackgroundKey = GlobalKey();
  Size _readingBackgroundSize = Size.zero;
  final _viewportKey = GlobalKey();
  final _bottomControlsKey = GlobalKey();
  final _classicControlsKey = GlobalKey();
  final _readerCapsuleKey = GlobalKey();
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _readerNotice;
  String? _readerToastMessage;
  bool _readerToastImmediateDismiss = false;
  Timer? _readerToastTimer;
  bool? _readerNoticeClassic;
  bool _pageBoundaryNotice = false;
  final _pagedKey = GlobalKey<ReaderPagedViewState>();
  final _playerPillHostKey = GlobalKey<ReaderPlayerPillHostState>();
  final _fullPageTurnController = ReaderFullPageTurnController();
  ReaderChapterLayout? _chapterLayout;
  int _layoutDisplayRevision = -1;
  ReaderPageMode? _layoutMode;
  int _layoutRevision = 0;

  /// Bumped whenever [_ideas] changes. Cached layouts remember the revision they
  /// were measured with, so a chapter is re-measured once its paragraph bubbles
  /// arrive even though the text, font and viewport are unchanged.
  int _ideasRevision = 0;
  int _layoutIdeasRevision = -1;

  /// Whether the cached layout was measured with bubbles visible. Toggling
  /// the 段评气泡 switch must re-measure: the bubble placeholders change
  /// the text layout, so the cached layout is not reusable across a toggle.
  bool _layoutBubblesVisible = true;

  /// Paragraph ids of this chapter carrying a locally saved 划线.
  Set<int> _underlines = const {};

  /// Explicit per-paragraph colors; absent ids follow the active theme color.
  Map<int, int> _paragraphUnderlineColors = const {};

  /// Locally saved character-range 划线 of this chapter (the selection-model
  /// records; paragraph ones live in [_underlines]).
  List<ReaderRangeUnderline> _rangeUnderlines = const [];

  /// The live text selection — a whole paragraph right after a long press,
  /// then reshaped character-by-character by dragging a handle. Cleared on an
  /// outside tap, a scroll or a page turn, like the official selection.
  // Note: 选区模型（坐标空间、几何注册表、非模态操作条）—
  // 见 .agents/notes/implemented/feature/2026-09-19-reader-selection-model.md
  ReaderTextSelection? _selection;
  bool _mouseSelection = false;
  double? _mouseSelectionScroll;

  /// Palette plus hit-test registry, rebuilt per layout so stale blocks can
  /// never answer a drag from the previous chapter.
  ReaderSelectionScope? _marksScope;
  ReaderChapterLayout? _marksScopeLayout;
  final _selectionOverlayKey = GlobalKey();

  /// True while the action bar is up in the page overlay. It is non-modal —
  /// the official PopupWindow is too — so the drag handles stay touchable
  /// while it shows, and a tap outside it cancels the selection.
  bool _selectionBarOpen = false;

  /// The long-press point or the handle position at drag end.
  Offset _selectionBarAnchor = Offset.zero;

  /// True while a long-press drag is reshaping the selection without the
  /// finger ever having grabbed a handle (官方不抬手拖动).
  bool _longPressDragging = false;

  int _underlineRevision = 0;
  int _layoutUnderlineRevision = -1;
  int _textOffset = 0;
  int _pageIndex = 0;
  Map<String, dynamic>? _savedPosition;
  bool _needsRestore = true;
  bool _requestedStartAtEnd = false;

  List<ReaderBookmark> _pageBookmarks = const [];
  int _pageBookmarksGeneration = 0;
  Future<BookDetail>? _readerBookDetailFuture;

  ReaderBookmarkStore get _bookmarkStore =>
      widget.bookmarkStore ?? ReaderBookmarkStore.instance;

  ReaderUnderlineStore get _underlineStore =>
      widget.underlineStore ?? ReaderUnderlineStore.instance;

  ReaderStore get _readerStore => widget.readerStore ?? LibraryStore.instance;

  // Note: Route/lifecycle ownership and SDK 36 compatibility; see
  // .agents/notes/implemented/bug-fix/2026-10-12-reader-system-bars.md.
  // The paragraph-ideas sheet is the reader's own modal (#57): opening it
  // pushes a route, which would otherwise flip [_routeCurrent] off and
  // bring the status bar back. While the sheet is open the viewer is still
  // reading, so immersive stays on; other routes still release it.
  bool _ideasSheetOpen = false;

  DateTime _desktopWheelAt = DateTime.fromMillisecondsSinceEpoch(0);
}

/// A neighbouring chapter whose layout was measured while the reader was on
/// another chapter. The signature fields let `_prepareLayout` reject a stale
/// entry instead of trusting the key alone.
class _PreparedChapterLayout {
  const _PreparedChapterLayout({
    required this.chapterId,
    required this.version,
    required this.spec,
    required this.bubblesVisible,
    required this.contentText,
    required this.replacement,
    required this.replacementSignature,
    required this.ideas,
    required this.underlines,
    required this.paragraphUnderlineColors,
    required this.layout,
  });

  final String chapterId;
  final String version;
  final ReaderLayoutSpec spec;
  final bool bubblesVisible;
  final String contentText;
  final TextReplacementResult? replacement;
  final String replacementSignature;
  final ChapterIdeas ideas;
  final Set<int> underlines;
  final Map<int, int> paragraphUnderlineColors;
  final ReaderChapterLayout layout;

  /// Builds the reusable entry from a finished slice job.
  factory _PreparedChapterLayout.fromJob(
    _PreparedLayoutJob job,
    ReaderChapterLayout layout,
  ) => _PreparedChapterLayout(
    chapterId: job.chapterId,
    version: job.version,
    spec: job.spec,
    bubblesVisible: job.bubblesVisible,
    contentText: job.contentText,
    replacement: job.replacement,
    replacementSignature: job.replacementSignature,
    ideas: job.ideas,
    underlines: job.underlines,
    paragraphUnderlineColors: job.paragraphUnderlineColors,
    layout: layout,
  );
}

/// An in-progress, slice-by-slice layout measurement of one chapter.
class _PreparedLayoutJob {
  _PreparedLayoutJob({
    required this.key,
    required this.chapterId,
    required this.version,
    required this.spec,
    required this.bubblesVisible,
    required this.contentText,
    required this.replacement,
    required this.replacementSignature,
    required this.ideas,
    required this.underlines,
    required this.paragraphUnderlineColors,
    required this.builder,
  });

  final String key;
  final String chapterId;
  final String version;
  final ReaderLayoutSpec spec;
  final bool bubblesVisible;
  final String contentText;
  final TextReplacementResult? replacement;
  final String replacementSignature;
  final ChapterIdeas ideas;
  final Set<int> underlines;
  final Map<int, int> paragraphUnderlineColors;
  final ReaderChapterLayoutBuilder builder;
}
