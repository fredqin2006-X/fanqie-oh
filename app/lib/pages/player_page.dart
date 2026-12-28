import '../widgets/tablet_layout.dart';
import '../services/drama_feature_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/audio_floating_routes.dart';
import '../services/app_log.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart'
    show AndroidViewController, PlatformViewsService, StandardMessageCodec;

import '../models/audio_extra.dart' show RelatedWork;
import '../models/media_item.dart';
import '../models/playlet_comment.dart';
import '../models/series_detail.dart';
import '../models/related_series.dart';
import '../widgets/player/related_series_sheet.dart';
import 'detail_page.dart' show openBookDetail;
import 'about_page.dart' show AboutPage;
import 'series_detail_page.dart' show SeriesDetailPage;
import '../services/api_client.dart';
import '../services/backend_transport.dart' show BackendRequest;
import '../services/player_panel_preferences.dart';
import '../services/watched_episodes.dart';
import 'listen_mode_page.dart';
import '../services/episode_source_cache.dart';
import '../services/bytevc2_transcode.dart';
import '../services/fair_memory.dart';
import '../services/drama_cache_preferences.dart';
import '../services/drama_download_store.dart';
import '../services/drama_downloader.dart';
import '../services/connectivity_status.dart';
import 'drama_download_sheet.dart';
import '../services/library_store.dart';
import '../services/native_player.dart';
import '../services/playback_issue.dart';
import '../services/player_failure_report.dart';
import '../services/player_history.dart';
import '../services/player_layout_preferences.dart';
import '../services/player_load_diagnostics.dart';
import '../services/player_preferences.dart';
import '../services/pip_service.dart';
import '../services/player_style_config.dart';
import '../services/quality_memory.dart';
import '../services/swipe_guide_store.dart';
import '../widgets/player/playlet_comment_panel.dart';
import '../widgets/player/playlet_danmaku_layer.dart';
import '../widgets/player/playlet_danmaku_loader.dart';
import '../widgets/player/playlet_danmaku_settings.dart';
import '../widgets/player/story_player_panel.dart';
import '../widgets/player/player_feedback.dart';
import '../platform/harmony_floating_window.dart';
import '../widgets/player/native_video_surface.dart';
import '../widgets/player/player_split_panel.dart';
import '../widgets/player/player_toast.dart';
import '../widgets/video_player_chrome.dart';

part 'player_page_floating.dart';
part 'player_page_overlays.dart';
part 'player_page_preload.dart';
part 'player_page_progress.dart';
part 'player_page_recovery.dart';
part 'player_page_windowing.dart';

class PlayerPage extends StatelessWidget {
  final String bookId;
  final String kind;
  final String title;
  final String cover;
  final List<Chapter> eps;
  final int startIndex;

  /// Explicit entry position; null preserves the episode's saved progress.
  final Duration? startPosition;
  final Future<Map<String, dynamic>> Function(Chapter)? contentLoader;
  final NativePlayer Function()? playerFactory;
  final ReaderStore? historyStore;
  final SeriesDetail? initialSeriesDetail;
  final PlayerLoadDiagnostics? loadDiagnostics;

  /// 底部 band 装饰数据的可注入 loader（默认走 ApiClient，best-effort：
  /// 失败就缺省，不打扰播放）。测试注入用。
  final Future<SeriesDetail> Function(String bookId)? seriesLoader;

  /// 弹幕取数的可注入实现（默认走 ApiClient.playletDanmaku）。测试注入用，
  /// 与 [seriesLoader] 同一套缝。
  final Future<PlayletCommentPage> Function(DanmakuFetchRequest request)?
  danmakuFetcher;

  /// 热评取数的可注入实现（默认走 ApiClient.playletHotComments），参数是
  /// 剧集 id 与当前集 vid。测试注入用，与 [danmakuFetcher] 同一套缝。
  final Future<PlayletCommentPage> Function(String seriesId, String vid)?
  hotCommentsLoader;

  /// 官方短剧播放页形态（`apf.xml`）：竖屏无运输条、单击=播放/暂停。
  /// 详情页的电影/电视剧走通用形态（默认 false）。
  final bool shortSeries;
  final bool startFullscreen;

  /// 播放页信息层的 AI 声明行。
  final bool aiGenerated;

  /// 进页即全屏（并请求横屏）。官方 feed 卡片右侧的横屏钮不是「观看全集」
  /// 的同一条路：它 `transformToLandActivity` → 起独立
  /// `ShortSeriesLandActivity`（`jq3/x.java:4499-4538`，manifest 锁
  /// `userLandscape`），页面一起来就是横屏全屏。本地用同一个播放页承载，
  /// 靠这个参数在进页时置全屏态。
  final bool openFullScreen;

  /// 离线下载引擎与缓存的注入缝（测试用）。缺省用全局单例 —— 生产环境
  /// 下载队列就是进程级的一个，测试里换成假实现才不碰 Hive 与真网。
  final DramaDownloader? downloader;
  final DramaDownloadStore? store;

  const PlayerPage({
    super.key,
    required this.bookId,
    this.kind = 'video',
    required this.title,
    this.cover = '',
    required this.eps,
    required this.startIndex,
    this.startPosition,
    this.contentLoader,
    this.playerFactory,
    this.historyStore,
    this.loadDiagnostics,
    this.seriesLoader,
    this.initialSeriesDetail,
    this.danmakuFetcher,
    this.hotCommentsLoader,
    this.shortSeries = false,
    this.startFullscreen = false,
    this.aiGenerated = false,
    this.openFullScreen = false,
    this.downloader,
    this.store,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    // 移除整个播放会话，沿用退出页面时的请求作废、进度保存与播放器释放。
    builder: (context, visible, _) => visible
        ? _PlayerSession(this)
        : Scaffold(
            appBar: AppBar(title: const Text('短剧')),
            body: Center(child: Text(DramaFeaturePreferences.hiddenReason)),
          ),
  );
}

class _PlayerSession extends StatefulWidget {
  const _PlayerSession(this.page);
  final PlayerPage page;

  @override
  State<_PlayerSession> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<_PlayerSession>
    with WidgetsBindingObserver {
  PlayerPage get _page => widget.page;

  late int _index;
  late String _historyKind = _page.kind;
  int? _activeIndex;
  bool _hasDisplayed = false;
  bool _decoderRecoveryUsed = false;
  String? _decoderRecoveryEpisodeId;
  _DecoderRecovery? _decoderRecovery;
  Timer? _decoderRecoveryTimer;
  double? _restoredPlaybackRate;
  NativePlayer? _player;
  Timer? _progressTimer;
  // 小米公平运行内存 KILL 广播的刷盘注销函数，见 reader_page.dart。
  VoidCallback? _unregisterFairMemoryFlush;
  bool _initVideo = false;
  bool _autoAdvancing = false;
  bool _paging = false;
  final GlobalKey _pipVideoRectKey = GlobalKey();
  bool _pipEntryPending = false;
  bool? _pipSupported;
  bool _pipUpdateScheduled = false;
  ({int width, int height, bool auto, Rect? sourceRect})? _lastPipUpdate;

  Completer<void>? _pagingSettled;
  int? _pendingCompletion;
  NativePlayer? _pendingAutoplay;
  PlaybackIssue? _error;
  PlayerFailureReport? _failureReport;
  int _loadGeneration = 0;
  final Stopwatch _watchTime = Stopwatch();
  final List<StreamSubscription<dynamic>> _subs = [];
  Future<void> _releases = Future<void>.value();
  late final EpisodeSourceCache _sources;
  // 本次播放会话中失败的本地源，联网时绕开，避免重试仍命中坏缓存。
  final Set<String> _failedOfflineSources = {};
  int? _floatingOwner;
  _FloatingAttempt? _pendingFloating;
  AppLifecycleState? _lastLifecycleState;
  bool get _floating => _floatingOwner != null;

  DramaDownloadStore get _downloadStore =>
      _page.store ?? HiveDramaDownloadStore.instance;

  DramaDownloader get _downloader =>
      _page.downloader ?? DramaDownloader.instance;
  late final PlayerLoadDiagnostics _diagnostics;
  PlayerLoadTrace? _loadTrace;
  Timer? _prefetchTimer;
  int? _prefetchQueuedGeneration;

  /// 边看边往后缓存（见 [_scheduleAutoCache]）。
  Timer? _autoCacheTimer;

  /// 已经为哪一集排过自动缓存，避免同一集反复入队。
  int? _autoCacheFor;

  /// 待触发的调度是为哪一集排的（同一集反复出首帧不推迟截止时间）。
  int? _autoCacheTimerIndex;

  /// 播放器最近一次**实际选中**的短边质量（按 [QualityMemory] 的名字套用，
  /// 或用户在画质菜单里换档）。null = 没选过档，播的是上游默认流。
  int? _renditionQualityHeight;
  int? _prefetchAttemptedGeneration;

  /// 还没出画面的这一集失败后，还能静默重来几次（见 [_retrySilently]）。
  int _silentRetriesLeft = 0;
  DecoderRetry? _decoderRetry;

  /// 静默重试只在这之前发起：网络整个卡死时，加载封面不能一直挂着，
  /// 到点就把错误和「重试」交给用户。
  DateTime _silentRetryUntil = DateTime.now();
  static const _silentRetryWindow = Duration(seconds: 20);
  bool _lastAutoplay = true;

  /// 当前集快播完时在后台建好的下一集播放器（见 [_updateWarmNext]）。
  _WarmEpisode? _warm;

  /// 「左右滑动可调整进度」首次引导（每台设备一次，`of3/a`）。
  bool _seekHintVisible = false;
  Timer? _seekHintTimer;

  /// 已看集（选集面板灰字）。
  ///
  /// 官方按 **vid 逐集**记录（`hj3/r0.java:445` 的 `bf3.b.b.q(seriesId, vid)`），
  /// 本地同样以**剧集 id** 为准：`_watchedIds` 是持久化的稳定集合，
  /// 渲染时再映射成下标（`watchedIndexes`）。
  /// 曾经这里用「续播点之前的集都算已看」推断，跳集时会标错，已废弃。
  Set<String> _watchedIds = <String>{};
  WatchedEpisodes get _watched =>
      WatchedEpisodes(_page.historyStore ?? LibraryStore.instance);

  /// 底部 band 装饰（官方截图第二十二轮）：完结状态与原著书卡，
  /// best-effort 拉取，失败保持缺省。
  SeriesDetail? _seriesDetail;
  String? _seriesStatus;
  RelatedWork? _originalBook;

  /// 官方入口计数（`SeriesCommentView` 读 `du4.a.e()` 并回写 videoData）；
  /// 0 表示「还没有人评论」，入口按官方文案显示「评论」。
  int _commentCount = 0;
  bool _externalPanelOpen = false;
  bool _switchingSeries = false;

  /// 选集面板头部用的剧信息（官方 `aa8.xml:7-15`）。
  String _seriesTitle = '';
  String _seriesCover = '';
  String _episodeLabel = '';

  /// 官方「画面撑满」（SP `is_fill_screen`）。
  bool _fillScreen = false;
  int _panelPrefsGeneration = 0;
  bool? _panelPrefsOrientation;

  /// 官方「默认静音」：**不落盘**，只在进程内（`tm3/b.java:17-20`）。
  bool _defaultMute = PlayerPanelPreferences.defaultMute;

  void _setState(VoidCallback fn) => setState(fn);

  PlayerHistory get _history =>
      PlayerHistory(_page.historyStore ?? LibraryStore.instance);
  Duration _duration = Duration.zero;
  bool _playing = false;

  bool _current(int generation, [NativePlayer? player]) =>
      mounted &&
      generation == _loadGeneration &&
      (player == null || identical(player, _player));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(HarmonyFloatingWindow.load());
    PipService.instance.inPictureInPicture.addListener(
      _onPictureInPictureChanged,
    );
    // 小米公平运行内存：KILL 广播到达时刷一次播放进度，避免被杀丢进度。
    _unregisterFairMemoryFlush = FairMemoryService.instance
        .registerFlushHandler(_persistProgress);
    if (!isWindowsDesktop) {
      unawaited(
        NativePlayer.setKeepScreenOn(true).catchError((
          Object error,
          StackTrace stack,
        ) {
          AppLog.w(
            'player-awake',
            'PlayerPage keep screen on failed',
            error: error,
            stack: stack,
          );
        }),
      );
    }
    if (isAndroidPlatform) unawaited(_loadPictureInPictureSupport());
    _index = _page.eps.isEmpty
        ? 0
        : _page.startIndex.clamp(0, _page.eps.length - 1);
    // 已看集来自持久化记录，**不**从续播下标推断（F07 的核心修正）。
    unawaited(_loadWatched());
    // 「左右滑动可调整进度」每台设备一次（`of3/a`）。只在 store 已初始化时
    // 判定，测试里未打开的 box 不显示；横滑或超时后写回并隐藏。
    if (SwipeGuideStore.instance.ready &&
        !SwipeGuideStore.instance.seekHintShown) {
      _seekHintVisible = true;
      _seekHintTimer = Timer(const Duration(seconds: 5), _consumeSeekHint);
    }
    _diagnostics = _page.loadDiagnostics ?? PlayerLoadDiagnostics();
    _sources = EpisodeSourceCache(
      codecFallbackLoader: (episode) async => EpisodeSource.fromResponse(
        await (_page.contentLoader?.call(episode) ??
            ApiClient.instance.content(
              episode.itemId,
              tab: _page.kind == 'manju' ? '漫剧' : '短剧',
              mode: 'stream',
              codecFallback: true,
              purpose: PlaybackPurpose.foreground,
            )),
      ),
      loader: (episode, {required bool prefetch}) async =>
          EpisodeSource.fromResponse(
            await (_page.contentLoader?.call(episode) ??
                ApiClient.instance.content(
                  episode.itemId,
                  tab: _page.kind == 'manju' ? '漫剧' : '短剧',
                  mode: 'stream',
                  // 装了内置转码器就声明自己吃 bytevc2:核心才会把这一档的
                  // 地址给出来(#466),否则仍是原来的拒绝结论。
                  transcode: await Bytevc2TranscodeService.instance.available(),
                  purpose: prefetch
                      ? PlaybackPurpose.prefetch
                      : PlaybackPurpose.foreground,
                )),
          ),
    );
    if (_page.eps.isEmpty) {
      _error = PlaybackIssue.empty;
    } else {
      unawaited(_loadVideo());
    }
    unawaited(_loadBandExtras());
    unawaited(_loadHotComments());
    unawaited(_loadDanmakuPreference());
    unawaited(_loadDanmakuSettings());
    // 进度心跳每秒喂一次调度器：进预取区间补拉下一批、落未覆盖处补数。
    // 不挂在 200ms 进度流上，也不逐帧（上批逐帧滚动只属于渲染层）。
    _danmakuProgressTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_danmakuEnabled || !_playing || !_appActive) return;
      final player = _player;
      if (player == null || player.buffering || _paging || _error != null) {
        return;
      }
      _danmakuLoader.onProgress(player.position.inMilliseconds);
    });
  }

  /// 热评（官方 `SeriesHotCommentView`）：与评论计数同源，来自
  /// `comment/list` 的 `comment_source=4/count=20` 那次请求，
  /// 由 [hotOf] 在本地筛出（**不是接口字段**）。
  List<PlayletComment> _hotComments = const [];

  /// 弹幕（官方 `DanmakuRequestHelper`）：按 vid 取数，时间单位毫秒。
  /// 时间轴对象负责切集清空与去重（官方 container/l.java 的规则）。
  final DanmakuTimeline _danmaku = DanmakuTimeline();
  bool _danmakuEnabled = DanmakuPreference.defaultEnabled;

  /// 弹幕设置（官方 `danmaku_config` 五项，默认值同官方）。
  DanmakuSettings _danmakuSettings = const DanmakuSettings();

  /// 分段预加载 + seek 补数的调度器；一次只飞一个请求，旧响应按
  /// 代际作废。取数实现可注入（[PlayerPage.danmakuFetcher]）。
  late final DanmakuLoader _danmakuLoader = DanmakuLoader(
    fetch: _page.danmakuFetcher ?? _fetchDanmaku,
    onLoad: (page) {
      if (!mounted) return;
      final focus = _player?.position.inMilliseconds ?? 0;
      final retention = _danmaku.load(page, focusMs: focus);
      if (retention.dropped) {
        _danmakuLoader.noteRetainedRange(
          minOffsetMs: retention.minOffsetMs,
          maxOffsetMs: retention.maxOffsetMs,
          droppedBehind: retention.droppedBehind,
          droppedAhead: retention.droppedAhead,
          emptied: retention.emptied,
        );
      }
    },
  );

  /// 历史进度的 seek 发生在调度器 reset 之前时，先记在这里。
  /// 只对这一集有效，切走就丢。
  int? _danmakuResumeIndex;
  int? _danmakuResumeMs;

  Timer? _serviceRetryTimer;

  /// 在飞的弹幕请求取消柄：切集与销毁时作废（官方 `w()` dispose 的等价）。
  BackendRequest? _danmakuFlight;

  /// 进度心跳（1 秒节流）。
  Timer? _danmakuProgressTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
    // 画面撑满的缺省值取决于竖/横屏（`FillScreenDataManager.a()` 的
    // `e.q()` 分支），因此要等 MediaQuery 可用之后才能读。
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    unawaited(_loadPanelPreferences(portrait: portrait));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PipService.instance.inPictureInPicture.removeListener(
      _onPictureInPictureChanged,
    );
    _unregisterFairMemoryFlush?.call();
    _unregisterFairMemoryFlush = null;
    if (!isWindowsDesktop) {
      unawaited(
        NativePlayer.setKeepScreenOn(false).catchError((
          Object error,
          StackTrace stack,
        ) {
          AppLog.w(
            'player-awake',
            'PlayerPage release failed',
            error: error,
            stack: stack,
          );
        }),
      );
    }
    unawaited(_stopFloating());
    _serviceRetryTimer?.cancel();
    _progressTimer?.cancel();
    _prefetchTimer?.cancel();
    _autoCacheTimer?.cancel();
    _dropWarm();
    _danmakuProgressTimer?.cancel();
    _danmakuFlight?.cancel();
    _danmakuLoader.dispose();
    _danmaku.dispose();
    _seekHintTimer?.cancel();
    _sources.dispose();
    _loadTrace?.finish('disposed');
    ++_loadGeneration;
    _pagingSettled?.complete();
    _pagingSettled = null;
    _watchTime.stop();
    unawaited(_persistProgress());
    unawaited(_teardownPlayer());
    // 提示挂在根 Overlay 上，页面退出必须摘掉，否则会飘到下一页上。
    _decoderRecoveryTimer?.cancel();
    PlayerToast.hide();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AppLog.d(
      'player-decoder',
      jsonEncode({
        'phase': 'lifecycle',
        'state': state.name,
        'playerId': _player?.playerId,
        'nativeTimestampMs': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    _lastLifecycleState = state;
    _syncFloatingLifecycle(state);
    _loadTrace?.setAppActive(_playbackActive(state));
    _syncWatchClock();
    if (_playbackActive(state)) {
      _resumePendingAutoplay();
    } else {
      unawaited(_persistProgress());
      _dropWarm();
    }
    _updatePrefetch();
  }

  void _onPagingChanged(bool paging) {
    if (_paging == paging) return;
    _paging = paging;
    if (paging) {
      _pagingSettled = Completer<void>();
    } else {
      _pagingSettled?.complete();
      _pagingSettled = null;
      final completedGeneration = _pendingCompletion;
      _pendingCompletion = null;
      if (completedGeneration != null &&
          _current(completedGeneration) &&
          _activeIndex == _index) {
        unawaited(
          _selectEpisode(_index + 1, expectedGeneration: completedGeneration),
        );
      } else {
        _resumePendingAutoplay();
      }
    }
    _updatePrefetch();
  }

  /// 首次横滑或超时后收起引导并写回「已显示」（chrome 在
  /// `_startDragSeek`/`_endDragSeek` 里回调）。
  void _consumeSeekHint() {
    _seekHintTimer?.cancel();
    _seekHintTimer = null;
    if (!_seekHintVisible) return;
    setState(() => _seekHintVisible = false);
    unawaited(SwipeGuideStore.instance.markSeekHintShown());
  }

  Future<bool> _waitForPaging(int generation, [NativePlayer? player]) async {
    while (_current(generation, player) && _paging) {
      await _pagingSettled!.future;
    }
    return _current(generation, player);
  }

  bool get _appActive {
    final state = WidgetsBinding.instance.lifecycleState;
    return _playbackActive(state);
  }

  void _resumePendingAutoplay() {
    final generation = _loadGeneration;
    unawaited(
      _tryAutoplay(generation).catchError((Object error) {
        _fail(error, generation);
      }),
    );
  }

  Future<void> _tryAutoplay(int generation) async {
    final player = _pendingAutoplay;
    if (isWindowsDesktop && player != null) {
      AppLog.d(
        'desktop-autoplay',
        'active=$_appActive lifecycle=${WidgetsBinding.instance.lifecycleState} paging=$_paging current=${_current(generation, player)}',
      );
    }
    if (player == null ||
        !_current(generation, player) ||
        !_appActive ||
        _paging) {
      return;
    }
    _pendingAutoplay = null;
    _loadTrace?.playRequested();
    await player.play();
    if (_current(generation, player) && !_appActive) {
      // The lifecycle can change while the platform acknowledges play.
      _pendingAutoplay = player;
      await player.pause();
    }
  }

  bool _canPrefetch(int generation, NativePlayer player) =>
      _current(generation, player) &&
      !_switchingSeries &&
      _appActive &&
      !_paging &&
      !_initVideo &&
      _error == null &&
      _activeIndex == _index &&
      player.firstFrameRendered &&
      player.playing &&
      !player.buffering &&
      _index + 1 < _page.eps.length;

  void _updatePrefetch() {
    final generation = _loadGeneration;
    final player = _player;
    if (player == null || !_canPrefetch(generation, player)) {
      _prefetchTimer?.cancel();
      _prefetchTimer = null;
      return;
    }
    if (_prefetchTimer != null ||
        _prefetchQueuedGeneration == generation ||
        _prefetchAttemptedGeneration == generation) {
      return;
    }
    final next = _page.eps[_index + 1];
    _prefetchTimer = Timer(const Duration(milliseconds: 750), () {
      _prefetchTimer = null;
      if (!_canPrefetch(generation, player)) return;
      _prefetchQueuedGeneration = generation;
      unawaited(
        _sources
            .prefetch(
              next,
              stillWanted: () {
                if (!_canPrefetch(generation, player)) return false;
                _prefetchAttemptedGeneration = generation;
                return true;
              },
            )
            .whenComplete(() {
              if (_prefetchQueuedGeneration == generation) {
                _prefetchQueuedGeneration = null;
              }
              if (_current(generation, player)) _updatePrefetch();
            }),
      );
    });
  }

  void _onFirstFrame(NativePlayer player, int generation) {
    if (!_current(generation, player) || !player.firstFrameRendered) return;
    _loadTrace?.firstFrame();
    if (!_initVideo && _activeIndex == _index) {
      _loadTrace?.finish('firstFrame');
      _finishDecoderRecovery(player, generation);
      if (!_hasDisplayed) {
        // Native create acknowledges preparation, not a usable CDN/decoder.
        // Keep the previous resume record until this episode is visible.
        // Note: .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md
        _hasDisplayed = true;
        _decoderRetry = null;
        // 首帧只更新续播记录。官方「已看」= `video_progress` SP 有该 vid 的
        // 条目（`com/dragon/read/video/d.java:56-58`），而 SP 只在**暂停/
        // 切集/保存进度**时写入（`video/d.java:122-126` 的调用点）——
        // 播放开始不写。因此已看标记挂在 _persistProgress 的保存点上，
        // 不在首帧（工单 F07「未出首帧/看完即走」用例）。
        unawaited(_persistProgress(markWatched: false));
        _syncWatchClock();
      }
    }
    _updatePrefetch();
    _updateWarmNext();
    _scheduleAutoCache(player);
  }

  Future<void> _teardownPlayer() {
    unawaited(_retirePendingFloating());
    final recovery = _decoderRecovery;
    if (recovery != null && recovery.generation != _loadGeneration) {
      _logDecoderRecovery('cancelled', recovery);
      _decoderRecoveryTimer?.cancel();
      _decoderRecovery = null;
    }
    // 这一集的调度还没到点就作废：换集/换流后的 2 秒不该再去排它。
    _autoCacheTimer?.cancel();
    _autoCacheTimer = null;
    _autoCacheTimerIndex = null;
    final old = _player;
    _player = null;
    _activeIndex = null;
    _hasDisplayed = false;
    _pendingAutoplay = null;
    _pendingCompletion = null;
    final cancellations = [
      for (final subscription in _subs) subscription.cancel(),
    ];
    _subs.clear();
    final release = () async {
      await Future.wait(cancellations);
      if (old != null) {
        try {
          if (old.isCreated) await old.pause();
        } finally {
          await old.dispose();
        }
      }
    }();
    // Every new session waits for all previously detached players, even if a
    // later request supersedes the request which initiated their teardown.
    _releases = Future.wait([
      _releases,
      release,
    ]).then<void>((_) {}).catchError((Object _) {});
    return _releases;
  }

  /// [silent] 是 [_retrySilently] 发起的重试：不重置重试次数，
  /// [avoidVariant] 是刚失败的那一档清晰度。
  Future<void> _loadVideo({
    bool refresh = false,
    bool autoplay = true,
    bool autoAdvance = false,
    bool silent = false,
    DecoderRetry? decoderRetry,
    String? avoidVariant,
    _DecoderRecovery? recovery,
  }) async {
    if (!mounted || _switchingSeries || _page.eps.isEmpty) return;
    _serviceRetryTimer?.cancel();
    _serviceRetryTimer = null;
    _loadTrace?.finish('superseded');
    final generation = ++_loadGeneration;
    final index = _index;
    _decoderRecoveryTimer?.cancel();
    if (_decoderRecovery != null && recovery == null) {
      _logDecoderRecovery('cancelled', _decoderRecovery!);
    }
    _decoderRecovery = recovery;
    _decoderRetry = decoderRetry;
    _restoredPlaybackRate = recovery?.rate;
    if (recovery != null) recovery.generation = generation;
    final episode = _page.eps[index];
    if (_decoderRecoveryEpisodeId != episode.itemId) {
      _decoderRecoveryEpisodeId = episode.itemId;
      _decoderRecoveryUsed = false;
    }
    if (!silent) {
      _silentRetriesLeft = 2;
      _silentRetryUntil = DateTime.now().add(_silentRetryWindow);
    }
    _lastAutoplay = autoplay;
    final trace = _loadTrace = _diagnostics.begin(
      attempt: generation,
      episode: index + 1,
      trigger: recovery != null
          ? 'decoderRecovery'
          : silent
          ? 'autoRetry'
          : refresh
          ? 'retry'
          : generation == 1
          ? 'initial'
          : 'switch',
      appActive: _appActive,
    );
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    _sources.retainOnly({
      episode.itemId,
      if (index + 1 < _page.eps.length) _page.eps[index + 1].itemId,
    });
    _progressTimer?.cancel();
    _watchTime.stop();
    unawaited(_persistProgress());
    // Include the speculative decoder's release in the recovery barrier.
    if (recovery != null) _dropWarm();
    final release = _teardownPlayer();
    // 重试一律重新取流：预热的播放器可能就是用旧地址建的。
    final warm = refresh || recovery != null ? null : _takeWarm(episode.itemId);
    if (refresh) _dropWarm();
    _watchTime.reset();
    setState(() {
      _initVideo = true;
      if (!silent && recovery == null) _autoAdvancing = autoAdvance;
      _error = null;
      _failureReport = null;
      _duration = Duration.zero;
      _playing = false;
    });

    NativePlayer? candidate;
    NativePlayer? adopted;
    try {
      EpisodeSource? warmSource;
      if (warm != null) {
        trace.source = 'warm';
        // 通常早已就绪；还在建的话，等它比从头再建一遍快。
        final ok = await warm.ready;
        if (ok && warm.player.lastError == null && _current(generation)) {
          adopted = warm.player;
          warmSource = warm.source;
        } else {
          unawaited(warm.player.dispose());
          if (!_current(generation)) return;
        }
      }
      final EpisodeSource source;
      int? renditionQualityHeight;
      if (recovery != null) {
        source = recovery.source;
        renditionQualityHeight = _renditionQualityHeight;
        trace.source = 'recovery';
      } else if (warmSource != null) {
        source = warmSource;
        renditionQualityHeight = warm!.renditionQualityHeight;
      } else {
        (source, renditionQualityHeight) = await _episodeSource(
          episode,
          refresh: refresh,
          avoidVariant: avoidVariant,
          decoderRetry: decoderRetry,
          trace: trace,
        );
      }
      if (!_current(generation)) {
        await adopted?.dispose();
        return;
      }
      _currentSource = source;
      AppLog.i(
        'player-quality',
        'trace=${source.sourceTraceId ?? '-'} attempt=${trace.attempt} '
            'episode=${trace.episode} source=${trace.source} '
            'count=${source.variants.length} '
            'currentMatch=${source.variants.any((v) => v.url == source.url)} '
            'qualities=[${source.variants.map((v) => '${v.name}:${v.qualityHeight}').join(',')}]',
      );
      // 取流响应携带的分集方向：目录里没有时由它补上「全屏观看」的判据。
      if (source.vertical case final bool vertical) {
        _episodeVerticals[episode.itemId] = vertical;
      }
      // 每次装载都重新认领：换集后没选过档就是 null，不留上一集的质量。
      _renditionQualityHeight = renditionQualityHeight;
      final sourceUri = Uri.tryParse(source.url);
      final isRemote =
          sourceUri != null &&
          (sourceUri.scheme == 'http' || sourceUri.scheme == 'https') &&
          sourceUri.host.isNotEmpty;
      if (!isRemote && sourceUri?.scheme != 'file') {
        throw const ApiException('获取播放地址失败');
      }
      trace.stage('releaseWait');
      await release;
      if (!_current(generation)) {
        await adopted?.dispose();
        return;
      }
      trace.stage('history');
      Map<String, dynamic>? saved;
      if (recovery == null) {
        try {
          saved = await _history.load(_page.bookId);
        } catch (_) {
          // Local storage is optional for starting a video.
        }
      }
      trace.stage('pagingBeforeCreate');
      if (!await _waitForPaging(generation)) {
        await adopted?.dispose();
        return;
      }
      if (saved?['kind'] == 'manju') _historyKind = 'manju';
      // 起播位置要在 create 之前算：原生把它当初始播放位置，在 prepare() 之前
      // 应用，避免「先按 0 开流、再 seek 到存档进度」多出来的一次开流往返。
      // 锚点等 create 成功后再消费：创建失败重试时它是唯一比历史存档新的进度。
      final pendingResume = _listenResume;
      final listenResumeMs = pendingResume != null && pendingResume.$1 == index
          ? pendingResume.$2.inMilliseconds
          : -1;
      final rawPosition = saved?['position'];
      final savedPosition = rawPosition is num ? rawPosition.toDouble() : 0.0;
      final rawDuration = saved?['duration'];
      final savedDuration = rawDuration is num && rawDuration.isFinite
          ? rawDuration.toDouble()
          : 0.0;
      final initialPosition = !_hasDisplayed && index == _page.startIndex
          ? _page.startPosition
          : null;
      final requestedMs = listenResumeMs >= 0
          ? listenResumeMs.toDouble()
          : initialPosition?.inMilliseconds.toDouble() ?? savedPosition * 1000;
      // 记录已播到末尾的不给起播位置（从头播）；记录没时长时由首个时长事件再校正。
      final startMs =
          recovery?.positionMs ??
          ((listenResumeMs >= 0 ||
                      initialPosition != null ||
                      resumeEpisodeIndex(saved, _page.eps) == index) &&
                  requestedMs.isFinite &&
                  requestedMs > 0 &&
                  requestedMs < 0x7fffffffffffffff &&
                  (savedDuration <= 0 || requestedMs < savedDuration * 1000)
              ? requestedMs.round()
              : null);
      await _mountPlayer(
        generation: generation,
        index: index,
        source: source,
        autoplay: autoplay,
        startMs: startMs,
        adopted: adopted,
        recovery: recovery,
        trace: trace,
        waitForPaging: true,
        onCandidate: (player) => candidate = player,
        onCreated: () {
          if (_listenResume == pendingResume) _listenResume = null;
        },
      );
    } catch (error) {
      if (_current(generation)) {
        _fail(error, generation);
      } else {
        await candidate?.dispose();
      }
    }
  }

  void _startProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      // A paused episode must not keep re-stamping its history record.
      // 5s 心跳与听书页一致：暂停/切集/退出都另有即时保存，只在这里兜底。
      if (_playing) unawaited(_persistProgress());
      _updateWarmNext();
    });
  }

  /// 供 [_loadVideo] 与 [_switchVariant] 共用的播放器创建、首帧接线、
  /// 偏好还原、弹幕定位、悬浮窗交接与起播收口链路。
  Future<void> _mountPlayer({
    required int generation,
    required int index,
    required EpisodeSource source,
    required bool autoplay,
    required int? startMs,
    NativePlayer? adopted,
    _DecoderRecovery? recovery,
    PlayerLoadTrace? trace,
    bool waitForPaging = false,
    bool keepActiveIndex = false,
    void Function(NativePlayer candidate)? onCandidate,
    VoidCallback? onCreated,
  }) async {
    trace?.stage('create');
    final player = adopted ?? _page.playerFactory?.call() ?? NativePlayer();
    onCandidate?.call(player);
    if (recovery != null) player.decoderOverride = 'software';
    _player = player;
    if (keepActiveIndex) {
      // `_teardownPlayer` 把 `_activeIndex` 一并清空了，换档换的是同一集的
      // 另一路流，所以必须补回来：它为 null 时 `enabled`（下传给 chrome）
      // 恒假，chrome 的 `_ready` 随之恒假，于是①单击画面不再切播放/暂停
      // （`_togglePlayback` 的 `!_ready` 早退）②`fitVideo` 落到 viewport
      // 而不是按源尺寸算出的 `layout.video`，画面被拉满整屏——换档后画面
      // 拉伸与点击失效是同一个真因，直到换集才会恢复。
      // Note: 换档清空 `_activeIndex` 引发的四个后果与本位置的取值依据 —
      // 见 .agents/notes/implemented/bug-fix/2026-10-14-quality-switch-clears-active-index.md
      _activeIndex = index;
    }
    if (adopted == null) {
      await player.create(source.url, source.keyHex, startMs: startMs);
    } else if (startMs != null) {
      // 预热时还不知道续播点，按 0 建的；有续播点就在起播前跳过去。
      await player.seek(Duration(milliseconds: startMs));
    }
    if (!_current(generation, player)) {
      await player.dispose();
      return;
    }
    if (player.lastError case final Object error) throw error;
    onCreated?.call();
    trace?.stage('initialize');
    final effectiveStartMs = startMs != null && startMs > 0 ? startMs : null;
    _subscribe(player, generation, startMs: effectiveStartMs);
    _onFirstFrame(player, generation);
    setState(() {});
    var rate = recovery?.rate ?? 1.0;
    if (recovery == null) {
      try {
        rate = await PlayerPreferences.loadPlaybackRate();
      } catch (_) {}
    }
    if (!_current(generation, player)) return;
    await player.setRate(rate);
    if (!_current(generation, player)) return;
    // 官方「默认静音」是**起播音量**（`tm3/b.java:17-20` 的静态标志），每次新建
    // 播放器都要重新套一遍。音量失败不能拖垮播放：官方音量只是表现层。
    try {
      await player.setVolume(
        recovery?.volume ??
            (_defaultMute ? 0 : PlayerPanelPreferences.sessionVolumeLevel),
      );
    } catch (_) {
      if (recovery != null) rethrow;
      // 忽略：默认音量不成立时保持播放器的默认音量。
    }
    if (!_current(generation, player)) return;

    final knownMs = player.duration.inMilliseconds;
    if (!keepActiveIndex &&
        effectiveStartMs != null &&
        knownMs > 0 &&
        effectiveStartMs >= knownMs) {
      await player.seek(Duration.zero);
      if (!_current(generation, player)) return;
    }
    if (effectiveStartMs != null &&
        (keepActiveIndex || knownMs == 0 || effectiveStartMs < knownMs)) {
      // chrome 的 onSeeked 只覆盖手势；恢复进度不通知的话，首批 hasMore=false 后
      // 调度器仍停在 0ms，目标位置补不到。越界（已 seek 到 0）时不设锚点。
      _rememberDanmakuResume(index, effectiveStartMs);
      if (_page.shortSeries &&
          _danmakuLoader.videoId == _page.eps[index].itemId) {
        _danmakuResumeIndex = _danmakuResumeMs = null;
        _onDanmakuSeek(Duration(milliseconds: effectiveStartMs));
      }
    }

    if (waitForPaging) {
      trace?.stage('pagingBeforePlay');
      if (!await _waitForPaging(generation, player)) return;
      setState(() {
        _activeIndex = index;
        _duration = player.duration;
        _playing = player.playing;
        _initVideo = false;
      });
    }
    trace?.stage('autoplayWait');
    if (recovery != null) _watchDecoderRecovery(player, generation);
    _onFirstFrame(player, generation);
    _pendingAutoplay = autoplay ? player : null;
    if (_floating) await _swapFloatingPlayer(player);
    if (!_current(generation, player)) return;
    await _tryAutoplay(generation);
    if (!_current(generation, player)) return;
    if (keepActiveIndex) {
      setState(() => _playing = player.playWhenReady);
    }
    _onFirstFrame(player, generation);
    _updatePrefetch();
    _syncWatchClock();
    _startProgressTimer();
  }

  void _fail(Object error, int generation) {
    if (!_current(generation)) return;
    if (_tryDecoderRecovery(error)) return;
    final recovery = _decoderRecovery;
    if (recovery != null) {
      _logDecoderRecovery('failed', recovery, error: error);
      _decoderRecoveryTimer?.cancel();
      _decoderRecovery = null;
    }
    final errorCode = error is NativePlaybackException ? error.errorCode : null;
    final httpStatusCode = switch (error) {
      NativePlaybackException() => error.httpStatusCode,
      ApiException() => error.statusCode,
      _ => null,
    };
    _loadTrace?.fail(
      errorCode: errorCode,
      httpStatusCode: httpStatusCode,
      errorCategory: switch (error) {
        FormatException() => 'format',
        StateError() => 'state',
        _ => PlaybackIssue.fromError(error).name,
      },
    );
    if (_currentSource?.url case final String url
        when url.startsWith('file:')) {
      _failedOfflineSources.add(url);
    }
    _sources.invalidate(_page.eps[_index].itemId);
    final issue = PlaybackIssue.fromError(error);
    // 编码不受支持是确定结论：静默重试只会再拿到同一种编码，直接给出原因。
    if (recovery == null &&
        issue.retryable &&
        _retrySilently(
          error: error,
          backoff: error is ApiException && (error.statusCode ?? 0) >= 500,
        )) {
      return;
    }
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    final sample = _diagnostics.latestSample;
    final failureReport = PlayerFailureReport(
      version: AboutPage.versionText,
      title: _page.title,
      bookId: _page.bookId,
      episodeId: _page.eps[_index].itemId,
      episode: _index + 1,
      attempt: generation,
      issue: issue,
      sample:
          sample?.attempt == generation &&
              sample?.episode == _index + 1 &&
              sample?.outcome == 'error'
          ? sample
          : null,
      duringPlayback: _hasDisplayed || recovery != null,
      errorCode: errorCode,
      httpStatusCode: httpStatusCode,
      upstreamCode: error is ApiException ? error.upstreamCode : null,
    );
    ++_loadGeneration;
    _progressTimer?.cancel();
    _watchTime.stop();
    unawaited(_persistProgress());
    unawaited(_teardownPlayer());
    // 小窗里播失败：状态改成暂停，用户可用小窗的关闭收起。
    if (_floatingOwner case final int owner) {
      unawaited(NativePlayer.updateFloating(owner: owner, playing: false));
    }
    setState(() {
      _error = issue;
      _autoAdvancing = false;
      _failureReport = failureReport;
      _initVideo = false;
      _playing = false;
    });
  }

  /// The source the current player was created from (includes the rendition
  /// list). The session-level quality choice lives in [QualityMemory],
  /// shared with the feed: the official client keeps the resolution on the
  /// engine for the session only; no cross-launch preference exists there,
  /// so none is stored here either.
  EpisodeSource? _currentSource;

  /// 按集记住的 `vertical`（官方 `VideoInfo.vertical`）。目录回包若已带该
  /// 字段，[Chapter.vertical] 优先；这里兜住「目录没有、取流响应才有」的
  /// 情况——播放页「全屏观看」的显隐只看当前集。
  final Map<String, bool> _episodeVerticals = {};

  /// 听书页回传的续看锚点 (集号, 进度)：[_openListenMode] 在自动连播跨集
  /// 时设置，只对匹配集的下一次 [_loadVideo] 生效一次——此时本地历史
  /// 存档还停在原集，听书进度比它新。
  (int, Duration)? _listenResume;

  /// Switches the playing episode to [variant]: reopen the crypto stream on
  /// the new rendition, keep the playback position and rate, and report the
  /// seek to the danmaku scheduler. The official client switches resolutions
  /// inside one engine session; here every rendition is its own encrypted
  /// URL, so an equivalent switch reopens the stream on the same episode.
  Future<void> _switchVariant(EpisodeVariant variant) async {
    final source = _currentSource;
    final player = _player;
    if (source == null || player == null || _initVideo) return;
    if (source.variants.every((v) => v.url != variant.url)) return;
    if (variant.url == source.url) return;
    final generation = ++_loadGeneration;
    _restoredPlaybackRate = null;
    final resume = player.position;
    final resumeMs = resume.inMilliseconds;
    final wasPlaying = _playing;
    final episode = _page.eps[_index];
    _decoderRetry = null;
    QualityMemory.remember(_page.bookId, variant.name);
    // 预热的下一集还是旧档位：作废，快播完时按新档位重新预热。
    _dropWarm();
    final switchedSource = source.withVariant(variant);
    _currentSource = switchedSource;
    _renditionQualityHeight = variant.qualityHeight > 0
        ? variant.qualityHeight
        : null;
    _progressTimer?.cancel();
    late final Future<void> release;
    setState(() {
      release = _teardownPlayer();
    });
    NativePlayer? candidate;
    try {
      final playable = await Bytevc2TranscodeService.playable(
        episode,
        switchedSource,
      );
      await release;
      if (!_current(generation)) return;
      await _mountPlayer(
        generation: generation,
        index: _index,
        source: playable,
        autoplay: wasPlaying,
        startMs: resumeMs,
        keepActiveIndex: true,
        onCandidate: (fresh) => candidate = fresh,
      );
    } catch (error) {
      if (_current(generation)) {
        _fail(error, generation);
      } else {
        await candidate?.dispose();
      }
    }
  }

  void _subscribe(NativePlayer player, int generation, {int? startMs}) {
    _subs.addAll([
      player.bufferingStream.listen((_) {
        if (!_current(generation, player)) return;
        setState(() {});
        _syncWatchClock();
        _updatePrefetch();
      }),
      player.videoSizeStream.listen((_) {
        if (_current(generation, player)) setState(() {});
      }),
      player.textureIdStream.listen((_) {
        if (_current(generation, player)) setState(() {});
      }),
      player.firstFrameStream.listen((_) {
        if (!_current(generation, player)) return;
        _onFirstFrame(player, generation);
        setState(() {});
      }),
      player.durationStream.listen((duration) {
        if (!_current(generation, player)) return;
        // 起播时还不知道时长（MP4 头没解析完）：首个时长事件里退回从头，
        // 否则一进页面就停在片尾、play() 也推不动。
        if (startMs != null && startMs! >= duration.inMilliseconds) {
          startMs = null; // 只校正一次，后面的时长更新不再 seek。
          _danmakuResumeIndex = _danmakuResumeMs = null;
          unawaited(player.seek(Duration.zero));
        }
        if (_duration != duration) setState(() => _duration = duration);
      }),
      if (_page.shortSeries)
        player.playWhenReadyStream.listen((requested) {
          // A pause during buffering need not produce another playing=false.
          if (!requested && _current(generation, player)) {
            setState(() => _autoAdvancing = false);
          }
        }),
      player.playingStream.listen((playing) {
        if (!_current(generation, player)) return;
        if (isWindowsDesktop) {
          AppLog.d(
            'player-awake',
            'PlayerPage player=${player.playerId} playing=$playing',
          );
        }
        // 官方在暂停时写 video_progress：心跳改成 5s 后不能只靠它兜底。
        if (_playing && !playing) unawaited(_persistProgress());
        if (_playing != playing) {
          setState(() {
            _playing = playing;
            if (playing) _autoAdvancing = false;
          });
        }
        _syncWatchClock();
        _updatePrefetch();
        // 小窗的播放状态跟着变（系统按最后同步的位置 + 倍速外推）。
        if (_floatingOwner case final int owner) {
          unawaited(
            NativePlayer.updateFloating(
              owner: owner,
              playing: playing,
              positionMs: player.position.inMilliseconds,
              durationMs: player.duration.inMilliseconds,
            ),
          );
        }
      }),
      player.completedStream.listen((completed) {
        if (!_current(generation, player) || _activeIndex != _index) {
          return;
        }
        if (!completed) {
          _pendingCompletion = null;
          return;
        }
        // Completion must persist even when there is no next episode or a
        // paging gesture delays it. Each snapshot settles only new watch time.
        // Note: .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md
        unawaited(_persistProgress(completed: true));
        if (_page.shortSeries && _index + 1 >= _page.eps.length) {
          // Some backends stop before reporting completion, others after.
          setState(() {
            _autoAdvancing = false;
            _playing = false;
          });
          _syncWatchClock();
          return;
        }
        if (_paging) {
          _pendingCompletion = generation;
          return;
        }
        unawaited(_selectEpisode(_index + 1, expectedGeneration: generation));
      }),
      player.errorStream.listen((error) => _fail(error, generation)),
    ]);
  }

  void _syncWatchClock() {
    final state = WidgetsBinding.instance.lifecycleState;
    final active = _playbackActive(state);
    if (active &&
        !_switchingSeries &&
        _hasDisplayed &&
        _playing &&
        !(_player?.buffering ?? true) &&
        _error == null) {
      _watchTime.start();
    } else {
      _watchTime.stop();
    }
  }

  /// 保存当前集的续播进度；除首帧外的所有调用点都对应官方
  /// `video_progress` 的写入时机（暂停/切集/完成/退出），同时把该集
  /// 记为已看——官方「已看」判据就是这条进度记录存在
  /// （`br3/p0.java:47` -> `video/d.java:56-58`）。
  // Note: 已看标记曾挂首帧，2026-09-27 对齐官方保存点 —
  // 见 .agents/notes/implemented/bug-fix/2026-09-27-playlet-evidence-flips.md
  Future<void> _persistProgress({
    bool markWatched = true,
    bool completed = false,
  }) {
    final player = _player;
    final index = _activeIndex;
    if (player == null || index == null || !_hasDisplayed) {
      return Future<void>.value();
    }
    if (markWatched) unawaited(_markWatched(index));
    // Capture identity and progress before any await. All writes (including a
    // new episode's history entry) share this queue to preserve their order.
    final history = _historyEntry(index, player, completed: completed);
    final seconds =
        _watchTime.elapsedMicroseconds / Duration.microsecondsPerSecond;
    _watchTime.reset();
    return _history.save(history, watchedSeconds: seconds);
  }

  Future<void> _selectEpisode(int index, {int? expectedGeneration}) {
    if (!mounted ||
        _switchingSeries ||
        index < 0 ||
        index >= _page.eps.length ||
        index == _index ||
        (expectedGeneration != null && !_current(expectedGeneration))) {
      return Future<void>.value();
    }
    setState(() {
      _index = index;
      // 切集：官方清时间线整池重灌（container/l.java:1496-1528）。
      _danmaku.reset();
      // 热评按集取：先撤掉上一集的，免得新集画面上挂着旧热评。
      _hotComments = const [];
    });
    _loadDanmaku();
    unawaited(_loadHotComments());
    // _loadVideo invalidates prior work synchronously; no network or history
    // operation may delay recording the user's newest target.
    return _loadVideo(autoAdvance: expectedGeneration != null);
  }

  @override
  Widget build(BuildContext context) {
    // 设置页切「播放页布局」后要立刻换形态：偏好走全局 notifier，回到播放页
    // 时 chrome 与分屏面板一起重建，不依赖路由回弹时的偶然 build。
    return ListenableBuilder(
      listenable: Listenable.merge([
        PlayerLayoutPreferences.mode,
        PlayerLayoutPreferences.hasSavedMode,
      ]),
      builder: (context, _) => _chrome(PlayerLayoutPreferences.mode.value),
    );
  }

  Widget _chrome(PlayerLayoutMode layoutMode) {
    // 官方播放页开关来自 config.json（`PlayerBottomStyleConfig` 等），
    // 每次 build 重读，配置变化无需重启页面。
    final style = PlayerStyleConfig.instance;
    return VideoPlayerChrome.grouped(
      layoutMode:
          layoutMode == PlayerLayoutMode.immersive &&
              !PlayerLayoutPreferences.hasSavedMode.value &&
              TabletLayout.activeOf(context, minWidth: 840) &&
              _page.shortSeries &&
              !_page.openFullScreen
          ? PlayerLayoutMode.auto
          : layoutMode,
      splitPanel: _buildSplitPanel(),
      player: _player,
      restoredPlaybackRate: _restoredPlaybackRate,
      title: _page.title,
      episodes: _page.eps,
      currentIndex: _index,
      playingIndex: _activeIndex,
      duration: _duration,
      playing: _playing,
      // Snapshot the intent here: the old and new widgets can share the same
      // mutable player. A decoder stall is not a request to show controls.
      transientPlaybackGap:
          _page.shortSeries &&
          !_playing &&
          (_autoAdvancing ||
              (_player?.playWhenReady == true &&
                  (_player?.completed != true ||
                      _index + 1 < _page.eps.length))),
      shortSeries: _page.shortSeries,
      currentEpisodeVertical: _page.eps.isEmpty
          ? null
          : _page.eps[_index].vertical ??
                _episodeVerticals[_page.eps[_index].itemId],
      openFullScreen: _page.openFullScreen || _page.startFullscreen,
      watchedEpisodes: watchedIndexes(_watchedIds, _page.eps),
      interactionBlocked: _externalPanelOpen || _switchingSeries,
      showSeekHint: _seekHintVisible,
      onSeekHintConsumed: _consumeSeekHint,
      coverUrl: ApiClient.instance.absoluteUrl(_page.cover),
      enabled:
          _player != null &&
          _activeIndex != null &&
          !_initVideo &&
          _error == null,
      onPagingChanged: _onPagingChanged,
      onBackgroundPlaybackRequested: HarmonyFloatingWindow.supported
          ? _keepBackgroundPlayback
          : null,
      onSelectEpisode: _selectEpisode,
      onError: (error) => _fail(error, _loadGeneration),
      onSeeked: _page.shortSeries ? _onDanmakuSeek : null,
      series: PlayerSeriesChromeMeta(
        seriesId: isWindowsDesktop && _page.shortSeries ? _page.bookId : '',
        seriesTitle: _seriesTitle,
        seriesCover: _seriesCover,
        episodeLabel: _episodeLabel,
        synopsis: _seriesDetail?.intro ?? '',
        seriesStatus: _seriesStatus,
        originalBook: _originalBook,
        onOpenOriginalBook: _openOriginalBook,
        // 选集面板的关联原著条：官方由
        // `series_relate_book_config_v659.relate_book_in_episodes_dialog`
        // 控制且**默认 false**，本地照官方默认（配置里可打开）。
        relateBook: _episodeRelateBook,
        onOpenRelateBook: _episodeRelateBook == null ? null : _openOriginalBook,
        // 官方播放页标题行「剧名 >」（ql3/v0 `a1()`）与选集面板头部箭头
        // 都进剧集详情页（`series_detail`）。
        onOpenSeriesDetail: _page.shortSeries ? _openSeriesDetail : null,
        onOpenRelatedSeries:
            _page.shortSeries && (_seriesDetail?.hasRelatedSeries ?? false)
            ? () => unawaited(_openRelatedSeries())
            : null,
        aiGenerated: _page.aiGenerated,
      ),
      community: PlayerCommunityChromeBinding(
        commentCount: _commentCount,
        onOpenComments: _page.shortSeries ? _openComments : null,
        hotComments: _hotComments,
        onHotCommentTap: _page.shortSeries ? _openHotComment : null,
      ),
      danmaku: PlayerDanmakuChromeBinding(
        entries: _danmaku.entries,
        changes: _danmaku,
        enabled: _danmakuEnabled,
        onToggle: _page.shortSeries ? _toggleDanmaku : null,
        settings: _danmakuSettings,
        onSettingsChanged: _page.shortSeries
            ? (settings) => setState(() => _danmakuSettings = settings)
            : null,
      ),
      panel: PlayerPanelChromeBinding(
        fillScreen: _fillScreen,
        onFillScreenChanged: _page.shortSeries ? _setFillScreen : null,
        defaultMute: _defaultMute,
        onDefaultMuteChanged: _page.shortSeries ? _setDefaultMute : null,
        onPlaybackVolumeChanged: _setPlaybackVolume,
        // 听视频（官方 `jm3.d0.y()`）：暂停视频页播放，打开听书页；关闭时
        // 回传进度写回视频页续看。
        onOpenListenMode: _page.shortSeries && _page.eps.isNotEmpty
            ? () => unawaited(_openListenMode())
            : null,
        // 离线缓存（官方 `jm3.u`）：面板行 → 选集下载弹窗（弹窗头部可进
        // 管理页）。feed 面板未接（保持占位）。
        onOpenOfflineCache: _page.shortSeries && _page.eps.isNotEmpty
            ? () => unawaited(_openDownloadSheet())
            : null,
        // 官方 `oi3/k.P()` 门：上游只有单流时不显示清晰度行。
        qualityVariants: _currentSource?.variants ?? const [],
        currentQualityUrl: _currentSource?.url,
        onQualitySelected: _page.shortSeries
            ? (variant) {
                // 官方 `bgw`：切换的 Toast 立即出，不等换流完成。
                PlayerToast.show(context, '清晰度已成功切换至${variant.name}');
                unawaited(_switchVariant(variant));
              }
            : null,
        loadSample: () {
          final sample = _diagnostics.latestSample;
          if (sample == null ||
              _page.eps.isEmpty ||
              sample.attempt != _loadGeneration ||
              sample.episode != _index + 1) {
            return null;
          }
          return sample;
        },
      ),
      style: PlayerStyleChromeFlags(
        newPlayerBottomStyle: style.useNewPlayerBottomStyle,
        hasBanner: style.hasBanner,
        padNewBottomStyle: style.padNewBottomStyle,
        reverseClearScreen: style.reverseClearScreen,
        landscapeLockEnabled: style.landscapeLockEnabled,
      ),
      pip: PlayerPipChromeBinding(
        mode: isAndroidPlatform ? PipService.instance.inPictureInPicture : null,
        showButton: isAndroidPlatform,
        onEnter: isAndroidPlatform
            ? () => unawaited(_enterPictureInPicture())
            : null,
        onLayoutChanged: isAndroidPlatform
            ? _schedulePictureInPictureUpdate
            : null,
      ),
      child: _videoArea(),
    );
  }

  /// 已缓存的集 → 本地取流结果（`file://` + keyHex，回放时原生层从磁盘
  /// 读加密字节解密）；文件丢失、长度不符，或联网时已起播失败则回退在线。
  ///
  /// store 未就绪（Hive 未初始化的测试环境）直接跳过，不触碰 openBox。
  Future<EpisodeSource?> _offlineSource(Chapter episode) async {
    final store = _downloadStore;
    if (!store.isReady) return null;
    try {
      final cached = await store.episode(episode.itemId);
      if (cached == null) return null;
      final stat = await File(cached.filePath).stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          stat.size != cached.bytes) {
        return null;
      }
      final source = cached.toSource();
      if (_failedOfflineSources.contains(source.url) &&
          (await currentConnectivity()).online) {
        return null;
      }
      return source;
    } catch (_) {
      return null;
    }
  }

  /// 听书页与播放页共用的取流入口：离线优先，在线走取流缓存。
  Future<EpisodeSource?> _resolveSource(Chapter episode) async {
    final offline = await _offlineSource(episode);
    if (offline != null) return offline;
    return Bytevc2TranscodeService.playable(
      episode,
      await _sources.request(episode).future,
    );
  }

  Widget _videoArea() {
    final generation = _loadGeneration;
    void retry() {
      if (_current(generation)) unawaited(_loadVideo(refresh: true));
    }

    final player = _player;
    final texture = player?.textureId;
    final inPictureInPicture = PipService.instance.inPictureInPicture.value;
    _schedulePictureInPictureUpdate();
    // 加载期不铺封面：封面是竖图，铺进 16:9 盒里会被裁成一条，也容易让人
    // 以为盒子尺寸来自封面（实际是屏幕/解码尺寸）。这里只留黑底 + 加载圈。
    final waiting =
        _initVideo ||
        texture == null ||
        player == null ||
        !player.firstFrameRendered ||
        player.videoWidth <= 0 ||
        player.videoHeight <= 0;
    final playerId = player?.playerId;
    // 普通全页播放与推荐流统一走 Texture（SurfaceProducer），避免默认
    // AndroidView（TLHC/VirtualDisplay）承载 SurfaceView 在部分 Android 机型与
    // 驱动下抢占解码输出导致首帧回调不触发、卡在「正在加载第 1 集」。
    // 仅在真正进入或处于系统画中画时，才挂载 Hybrid Composition 的
    // SurfaceView PlatformView 供系统 PiP 合成使用。
    final usePipSurface =
        isAndroidPlatform &&
        _pipSupported == true &&
        playerId != null &&
        (inPictureInPicture || _pipEntryPending);
    return Stack(
      key: _pipVideoRectKey,
      fit: StackFit.expand,
      children: [
        if (texture != null)
          RotatedBox(
            quarterTurns: _player!.videoRotationCorrection ~/ 90,
            // iOS 与桌面一样由进程内的 media_kit 出画,没有 Texture 可画。
            child: usePipSurface
                // PipVideoPlatformView is a passive video-output SurfaceView.
                // Use Hybrid Composition (initExpensiveAndroidView) so the
                // SurfaceView attaches to the real window hierarchy instead of
                // a TLHC VirtualDisplay, and keep hit-testing transparent so
                // controls gestures stay untouched.
                ? IgnorePointer(
                    child: ExcludeFocus(
                      child: PlatformViewLink(
                        key: ValueKey('pip-player-surface-$playerId'),
                        viewType: 'fqapp/native_player_surface',
                        surfaceFactory: (context, controller) =>
                            AndroidViewSurface(
                              controller: controller as AndroidViewController,
                              gestureRecognizers:
                                  const <
                                    Factory<OneSequenceGestureRecognizer>
                                  >{},
                              hitTestBehavior:
                                  PlatformViewHitTestBehavior.transparent,
                            ),
                        onCreatePlatformView: (params) =>
                            PlatformViewsService.initExpensiveAndroidView(
                                id: params.id,
                                viewType: 'fqapp/native_player_surface',
                                layoutDirection:
                                    Directionality.maybeOf(context) ??
                                    TextDirection.ltr,
                                creationParams: {'playerId': playerId},
                                creationParamsCodec:
                                    const StandardMessageCodec(),
                              )
                              ..addOnPlatformViewCreatedListener(
                                params.onPlatformViewCreated,
                              )
                              ..create(),
                      ),
                    ),
                  )
                : isWindowsDesktop || isMacOSDesktop || isIOSPlatform
                ? DesktopPlatform.instance.videoSurface(
                    texture,
                    key: const ValueKey('player-texture'),
                  )
                : NativeVideoSurface(
                    key: const ValueKey('player-texture'),
                    textureId: texture,
                  ),
          ),
        if (!inPictureInPicture && _error != null)
          PlayerErrorFeedback(
            key: const ValueKey('player-error'),
            issue: _error!,
            report: _failureReport,
            onRetry: _page.eps.isEmpty || !_error!.retryable ? null : retry,
          ),
        if (!inPictureInPicture &&
            _error == null &&
            (waiting || _player!.buffering))
          PlayerLoadingFeedback(
            key: ValueKey('player-loading-$generation'),
            label: waiting
                ? _page.eps[_index].hasKnownIndex
                      ? '正在加载第 ${_index + 1} 集'
                      : '正在加载当前视频'
                : null,
            onRetry: retry,
          ),
      ],
    );
  }
}
