import 'desktop_volume_control.dart';
import '../services/desktop_platform.dart';
import 'desktop_video_chrome.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior, kTouchSlop;
import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';

import '../models/audio_extra.dart';
import '../models/media_item.dart';
import '../services/drama_orientation.dart';
import '../services/episode_source_cache.dart';
import '../services/haptic_preferences.dart';
import '../services/ios_audio_session.dart';
import '../services/native_player.dart';
import '../services/playback_format.dart';
import '../services/playback_gesture_levels.dart';
import '../platform/player_gesture_device.dart';
import '../platform/player_window_orientation.dart';
import '../platform/display_safe_area.dart';
import '../services/player_layout_preferences.dart';
import '../services/player_load_diagnostics.dart';
import '../services/player_preferences.dart';
import '../services/player_panel_preferences.dart';
import '../services/player_style_config.dart';
import '../services/player_system_ui.dart';
import '../services/reader_device.dart';
import '../services/short_series_font_scale.dart';
import '../models/playlet_comment.dart';
import 'home/home_design.dart';
import 'system_insets_scope.dart';
import 'player/playlet_clear_screen_button.dart';
import 'player/playlet_danmaku_layer.dart';
import 'player/playlet_danmaku_settings.dart';
import 'player/playlet_font_scale_sheet.dart';
import 'player/playlet_fullscreen_pill.dart';
import 'player/story_player_panel.dart';
import 'player/playlet_hot_comment_bar.dart';
import 'player/playlet_more_panel.dart';
import 'player/playlet_split_status_bar.dart';
import 'player/playlet_more_panel_light.dart';
import 'player/playlet_more_panel_side.dart';
import 'player/playlet_option_sheet.dart';
import 'player/quality_icon.dart';
import 'player/player_cover.dart';
import 'player/player_side_panel.dart';
import 'player/player_split_panel.dart' show SplitPanelAxis;
import 'player/player_statistics_overlay.dart';
import 'player/player_toast.dart';
import 'player/player_video_layout.dart';
import 'player/story_seek_bar.dart';
import 'player/video_player_chrome_config.dart';

export 'player/video_player_chrome_config.dart';

part 'video_player_landscape_seek.dart';
part 'player/video_player_chrome_desktop_host.dart';
part 'player/video_player_chrome_ios_media.dart';
part 'player/video_player_chrome_gestures.dart';
part 'player/video_player_chrome_panels.dart';
part 'player/video_player_chrome_system_ui.dart';
part 'player/video_player_chrome_split.dart';
part 'player/video_player_chrome_bars.dart';

// Note: 移除短剧互动入口的范围见
// .agents/notes/implemented/simplification/2026-09-26-playlet-social-controls.md
// Note: 截图形态、视频底边定位与触区取舍见
// .agents/notes/implemented/bug-fix/2026-09-26-playlet-portrait-layout.md

class VideoPlayerChrome extends StatefulWidget {
  final NativePlayer? player;

  /// A reconstructed player resumes its actual session speed rather than the
  /// saved default. Subsequent user speed selections still take precedence.
  final double? restoredPlaybackRate;
  final String title;
  final List<Chapter> episodes;
  final int currentIndex;
  final int? playingIndex;
  final Duration duration;
  final bool playing;
  final bool enabled;

  /// Automatic episode handoff or buffering with playback still requested.
  final bool transientPlaybackGap;

  /// System PiP state for the full-page Android player. The video subtree stays
  /// mounted while all Flutter controls and overlays are removed in PiP.
  final ValueListenable<bool>? pictureInPictureMode;
  final bool showPictureInPictureButton;
  final VoidCallback? onEnterPictureInPicture;
  final VoidCallback? onPictureInPictureLayoutChanged;

  /// 评论等由宿主打开的弹层也要中断画面手势。
  final bool interactionBlocked;
  final Widget child;
  final String coverUrl;
  final ValueChanged<bool>? onPagingChanged;

  /// 桌面 feed 的滚轮翻剧：宿主（如短剧推荐流）传入时，桌面 chrome 在视频
  /// 区把滚轮上下滚转成 ±1 的切剧请求；节流与边界由宿主负责。null 时
  /// 滚轮在视频区无动作（播放页不切剧）。
  final ValueChanged<int>? onWheelNavigate;
  final Future<void> Function(int) onSelectEpisode;
  final void Function(Object) onError;

  /// 已看集（选集面板灰字 `#66000000`，官方 `hj3/r0.java:224-235` 观看历史
  /// 的本地等价：续播点之前的集 + 本次会话播过的集，由宿主维护）。
  final Set<int> watchedEpisodes;

  /// 官方短剧播放页形态（`apf.xml` + `VideoGestureDetectLayout`）：竖屏没有
  /// 通用播放器的运输条（上一集/±10/暂停/下一集），暂停入口是单击画面
  /// （feed 卡同款）；横屏是官方底条（`c0i` 控制行 + `cw7` 进度块，见
  /// `_landscapeBar`）。详情页的电影/电视剧仍走通用形态（默认 false）。
  final bool shortSeries;

  /// 当前集的服务端方向（官方 `VideoInfo.vertical`）。为 null 时退回
  /// [episodes] 里当集的 [Chapter.vertical]；仍未知则保持旧行为（显示
  /// 「全屏观看」）。显隐判据见 `_hideFullscreenPill`。
  final bool? currentEpisodeVertical;

  /// 「作者声明：内容由AI生成」行（`video_detail.ai_usage_type`）。
  final bool aiGenerated;

  /// 「左右滑动可调整进度」首次引导（`@string/cha`，引导层距底 138dp，
  /// `of3/a.java`）。显示与否由宿主决定（每台设备一次）。
  final bool showSeekHint;
  final VoidCallback? onSeekHintConsumed;

  /// 官方底栏配置 `player_bottom_style_config`（`PlayerBottomStyleConfig.a()`）。
  /// 当前新栏按用户选定截图使用「选集 + 清屏图标」，清屏后用文字恢复；
  /// 这是本地外观选择，不将其推断成官方所有新栏配置的固定样式。
  /// 旧栏仍保留独立配置门，自动收起不切换底栏分支。
  final bool newPlayerBottomStyle;
  final bool hasBanner;

  /// 旧底栏（`jj3/i` + `bom.xml`）里「清屏」（图标 + 文案）与「还原」两项
  /// 只在 `NsUtilsDepend.isPadDevice() && PadFitPhaseTwo.newBottomStyle` 时
  /// 可见（`jj3/i.java:620-637`）。手机上的旧底栏只有「清晰度 / 倍速」，
  /// 没有清屏入口——不能凭 `PlayerBottomStyleConfig` 一个开关推断出来。
  final bool padNewBottomStyle;

  /// 官方 `func_reverse_of_clear_screen_v691.reverse`：为真时清屏整体不可用
  /// （`o.H1()` 的第一道门）。
  final bool reverseClearScreen;

  /// 官方 `landscape_func_config_v705.enable_lock`：横屏防误触锁的配置门，
  /// 默认关闭（`LandLockOptV705` 默认 false）。
  final bool landscapeLockEnabled;

  /// 评论入口：官方右栏第三项。计数 0 时文案是「评论」。为 null 时该项
  /// 不出现（官方该项本身默认 gone，见 \`res/layout/cjs.xml:11\`）。
  final int commentCount;
  final VoidCallback? onComments;

  /// 热评信息行（官方 `InfoPanelHotCommentView`）：列表来自 `hotOf` 的本地筛选，
  /// 为空时整条不出现。
  final List<PlayletComment> hotComments;
  final ValueChanged<PlayletComment>? onHotCommentTap;

  /// 更多面板的开关行（官方 `ShortSeriesMorePanelDialogV2`）：
  /// 画面撑满 / 默认静音。为 null 时该行不出现。
  final bool fillScreen;
  final ValueChanged<bool>? onFillScreenChanged;
  final bool defaultMute;
  final ValueChanged<bool>? onDefaultMuteChanged;

  /// 选集面板头部的剧信息（官方 \`aa8.xml:7-15\`）。
  /// Series identity for the Windows comment drawer; no playback behavior.
  final String seriesId;
  final String seriesTitle;

  /// 作品简介。桌面宽屏停靠面板在剧名/集数下展示；空串时不出现该段。
  final String synopsis;

  /// 标题行「剧名 >」点击 → 官方进剧集详情页（`series_detail`，ql3/v0
  /// `a1()` 的默认分支）。null 时不响应（非短剧形态）。
  final VoidCallback? onOpenSeriesDetail;
  final VoidCallback? onOpenRelatedSeries;
  final String seriesCover;
  final String episodeLabel;

  /// 选集面板的关联原著条（官方 `series_relate_book_config_v659`
  /// 的 `relate_book_in_episodes_dialog`，**默认 false**）。
  final EpisodeRelateBook? relateBook;
  final VoidCallback? onOpenRelateBook;

  /// 弹幕（官方 \`DanmakuRequestHelper\`）：时间轴条目 + 开关状态。
  final List<PlayletComment> danmaku;
  final Listenable? danmakuChanges;
  final bool danmakuEnabled;
  final VoidCallback? onToggleDanmaku;

  /// 弹幕设置（官方 `danmaku_config`）。回调为 null 时「弹幕设置」
  /// 入口不出现（官方 jm3.e 的 `e()` 门）。
  final DanmakuSettings danmakuSettings;
  final ValueChanged<DanmakuSettings>? onDanmakuSettingsChanged;

  /// 听视频（官方 `jm3.d0.y()`：打开听书模式页）。null 时浅色面板的
  /// 听视频行不出现（feed 长按未接）。
  final VoidCallback? onOpenListenMode;

  /// 离线缓存（官方 `jm3.u`：打开选集下载弹窗）。null 时浅色面板的
  /// 离线缓存行退化为「暂未支持」占位。
  final VoidCallback? onOpenOfflineCache;

  /// 可选播放档位（高→低）与当前档 URL。空列表 = 上游单流，
  /// 「清晰度」行不显示（官方 `oi3/k.P()` 门）。
  final List<EpisodeVariant> qualityVariants;
  final String? currentQualityUrl;
  final ValueChanged<EpisodeVariant>? onQualitySelected;
  final Future<void> Function(double)? onPlaybackRateChanged;
  final Future<void> Function(double)? onPlaybackVolumeChanged;

  /// Await a pending native PiP handoff before deciding whether to pause.
  final Future<bool> Function()? onBackgroundPlaybackRequested;

  /// 当前加载尝试的诊断快照。统计浮层轮询时即时调用；宿主会用一个
  /// 闭包核对 attempt 与当前目标集，避免显示上一集的样本。
  final PlayerLoadSample? Function()? loadSample;

  /// 最终确定的 seek 目标（进度条拖动收尾、横滑收尾、±10s 快进/回拖、
  /// 播完重播回零）。横滑期间只预览，松手提交并上报收尾值；
  /// 对齐官方 `seekTo()` 的 `ON_SEEK_FINISH` 时机（l.java:1213-1227）。
  final void Function(Duration target)? onSeeked;

  /// 底部 band 的两块服务端装饰（官方截图第二十二轮）：完结状态
  /// （「选集 · 已完结 · 全82集」胶囊，`@string/ag_`/`e6r`）与
  /// 原著书卡（「原著《…》」，`/related` 的 book 关联）。缺省就不显示。
  final String? seriesStatus;
  final RelatedWork? originalBook;
  final VoidCallback? onOpenOriginalBook;

  /// 进页即全屏（官方 feed 的横屏钮是独立 `ShortSeriesLandActivity`，
  /// `jq3/x.java:4499`；本地等价是推播放页后立刻进入全屏态并请求横屏，
  /// 见 `_FullscreenRoundButton` 的调用方）。默认 false。
  final bool openFullScreen;
  final bool startFullscreen;

  /// 播放页布局偏好（设置页「外观 → 播放页布局」）。分屏只在宿主传入
  /// [splitPanel] 时生效；桌面走 [DesktopVideoChrome]，不消费该值。
  final PlayerLayoutMode layoutMode;

  /// 分屏下半区（竖屏）或右侧栏（横屏）。null = 退回沉浸式整屏。
  final Widget? splitPanel;

  const VideoPlayerChrome({
    super.key,
    required this.player,
    this.restoredPlaybackRate,
    this.title = '',
    required this.episodes,
    required this.currentIndex,
    this.playingIndex,
    required this.duration,
    required this.playing,
    this.transientPlaybackGap = false,
    this.enabled = true,
    this.pictureInPictureMode,
    this.showPictureInPictureButton = false,
    this.onEnterPictureInPicture,
    this.onPictureInPictureLayoutChanged,
    this.interactionBlocked = false,
    required this.child,
    this.coverUrl = '',
    this.watchedEpisodes = const <int>{},
    this.onPagingChanged,
    this.onWheelNavigate,
    required this.onSelectEpisode,
    required this.onError,
    this.shortSeries = false,
    this.currentEpisodeVertical,
    this.aiGenerated = false,
    this.showSeekHint = false,
    this.onSeekHintConsumed,
    this.seriesStatus,
    this.originalBook,
    this.onOpenOriginalBook,
    this.newPlayerBottomStyle = true,
    this.hasBanner = false,
    this.padNewBottomStyle = false,
    this.reverseClearScreen = false,
    this.landscapeLockEnabled = false,
    this.commentCount = 0,
    this.onComments,
    this.onSeeked,
    this.hotComments = const [],
    this.onHotCommentTap,
    this.seriesTitle = '',
    this.seriesId = '',
    this.synopsis = '',
    this.onOpenSeriesDetail,
    this.onOpenRelatedSeries,
    this.seriesCover = '',
    this.episodeLabel = '',
    this.relateBook,
    this.onOpenRelateBook,
    this.fillScreen = false,
    this.onFillScreenChanged,
    this.defaultMute = true,
    this.onDefaultMuteChanged,
    this.danmaku = const [],
    this.danmakuChanges,
    this.danmakuEnabled = true,
    this.onToggleDanmaku,
    this.danmakuSettings = const DanmakuSettings(),
    this.onDanmakuSettingsChanged,
    this.onOpenListenMode,
    this.onOpenOfflineCache,
    this.qualityVariants = const [],
    this.currentQualityUrl,
    this.onQualitySelected,
    this.onPlaybackRateChanged,
    this.onPlaybackVolumeChanged,
    this.onBackgroundPlaybackRequested,
    this.loadSample,
    this.openFullScreen = false,
    this.startFullscreen = false,
    this.layoutMode = PlayerLayoutMode.immersive,
    this.splitPanel,
  });

  /// 按业务领域分组的构造入口，减少宿主层平铺传递 60+ 散落参数。
  factory VideoPlayerChrome.grouped({
    Key? key,
    required NativePlayer? player,
    double? restoredPlaybackRate,
    String title = '',
    required List<Chapter> episodes,
    required int currentIndex,
    int? playingIndex,
    required Duration duration,
    required bool playing,
    bool transientPlaybackGap = false,
    bool enabled = true,
    bool interactionBlocked = false,
    required Widget child,
    String coverUrl = '',
    Set<int> watchedEpisodes = const <int>{},
    ValueChanged<bool>? onPagingChanged,
    ValueChanged<int>? onWheelNavigate,
    required Future<void> Function(int) onSelectEpisode,
    required void Function(Object) onError,
    void Function(Duration target)? onSeeked,
    bool shortSeries = false,
    bool? currentEpisodeVertical,
    bool showSeekHint = false,
    VoidCallback? onSeekHintConsumed,
    bool openFullScreen = false,
    Future<bool> Function()? onBackgroundPlaybackRequested,
    PlayerLayoutMode layoutMode = PlayerLayoutMode.immersive,
    Widget? splitPanel,
    PlayerSeriesChromeMeta series = const PlayerSeriesChromeMeta(),
    PlayerDanmakuChromeBinding danmaku = const PlayerDanmakuChromeBinding(),
    PlayerCommunityChromeBinding community =
        const PlayerCommunityChromeBinding(),
    PlayerPanelChromeBinding panel = const PlayerPanelChromeBinding(),
    PlayerStyleChromeFlags style = const PlayerStyleChromeFlags(),
    PlayerPipChromeBinding pip = const PlayerPipChromeBinding(),
  }) => VideoPlayerChrome(
    key: key,
    player: player,
    restoredPlaybackRate: restoredPlaybackRate,
    title: title,
    episodes: episodes,
    currentIndex: currentIndex,
    playingIndex: playingIndex,
    duration: duration,
    playing: playing,
    transientPlaybackGap: transientPlaybackGap,
    enabled: enabled,
    pictureInPictureMode: pip.mode,
    showPictureInPictureButton: pip.showButton,
    onEnterPictureInPicture: pip.onEnter,
    onPictureInPictureLayoutChanged: pip.onLayoutChanged,
    interactionBlocked: interactionBlocked,
    coverUrl: coverUrl,
    watchedEpisodes: watchedEpisodes,
    onPagingChanged: onPagingChanged,
    onWheelNavigate: onWheelNavigate,
    onSelectEpisode: onSelectEpisode,
    onError: onError,
    shortSeries: shortSeries,
    currentEpisodeVertical: currentEpisodeVertical,
    aiGenerated: series.aiGenerated,
    showSeekHint: showSeekHint,
    onSeekHintConsumed: onSeekHintConsumed,
    seriesStatus: series.seriesStatus,
    originalBook: series.originalBook,
    onOpenOriginalBook: series.onOpenOriginalBook,
    newPlayerBottomStyle: style.newPlayerBottomStyle,
    hasBanner: style.hasBanner,
    padNewBottomStyle: style.padNewBottomStyle,
    reverseClearScreen: style.reverseClearScreen,
    landscapeLockEnabled: style.landscapeLockEnabled,
    commentCount: community.commentCount,
    onComments: community.onOpenComments,
    onSeeked: onSeeked,
    hotComments: community.hotComments,
    onHotCommentTap: community.onHotCommentTap,
    seriesTitle: series.seriesTitle,
    seriesId: series.seriesId,
    synopsis: series.synopsis,
    onOpenSeriesDetail: series.onOpenSeriesDetail,
    onOpenRelatedSeries: series.onOpenRelatedSeries,
    seriesCover: series.seriesCover,
    episodeLabel: series.episodeLabel,
    relateBook: series.relateBook,
    onOpenRelateBook: series.onOpenRelateBook,
    fillScreen: panel.fillScreen,
    onFillScreenChanged: panel.onFillScreenChanged,
    defaultMute: panel.defaultMute,
    onDefaultMuteChanged: panel.onDefaultMuteChanged,
    danmaku: danmaku.entries,
    danmakuChanges: danmaku.changes,
    danmakuEnabled: danmaku.enabled,
    onToggleDanmaku: danmaku.onToggle,
    danmakuSettings: danmaku.settings,
    onDanmakuSettingsChanged: danmaku.onSettingsChanged,
    onOpenListenMode: panel.onOpenListenMode,
    onOpenOfflineCache: panel.onOpenOfflineCache,
    qualityVariants: panel.qualityVariants,
    currentQualityUrl: panel.currentQualityUrl,
    onQualitySelected: panel.onQualitySelected,
    onPlaybackRateChanged: panel.onPlaybackRateChanged,
    onPlaybackVolumeChanged: panel.onPlaybackVolumeChanged,
    loadSample: panel.loadSample,
    openFullScreen: openFullScreen,
    onBackgroundPlaybackRequested: onBackgroundPlaybackRequested,
    layoutMode: layoutMode,
    splitPanel: splitPanel,
    child: child,
  );

  @override
  // ignore: no_logic_in_create_state
  State<VideoPlayerChrome> createState() => isWindowsDesktop
      ? _WindowsVideoChromeHostState()
      : _VideoPlayerChromeState();
}

class _VideoPlayerChromeState extends State<VideoPlayerChrome>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  void _setState(VoidCallback fn) => setState(fn);
  late final PageController _pages;
  final _panel = DraggableScrollableController();
  final _panelExtent = ValueNotifier<double>(0);
  final _position = ValueNotifier<Duration>(Duration.zero);
  final _seekValue = ValueNotifier<double?>(null);

  /// Latest target of a relative +/-10s seek whose native call has not settled
  /// yet; back-to-back taps accumulate onto it instead of reusing the last
  /// acknowledged position.
  Duration? _pendingSeek;

  /// iOS 媒体会话（锁屏卡片 / 控制中心 / 耳机键）。非 iOS 或未接入时为空操作。
  ///
  /// 听书页自己会接一套 IosAudioSession；两处按「谁最后接入谁接管」协作，
  /// 播放页只在自己仍是接管方时清理，避免把听书的会话一起关掉。
  final String _iosMediaOwner = NativePlayer.allocateRemoteOwner();
  bool _iosMediaArmed = false;
  DateTime? _lastIosMediaPush;
  late final _timeline = Listenable.merge([_position, _seekValue]);
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<bool>? _playWhenReadySubscription;
  Timer? _hideTimer;
  Timer? _doubleTapGuard;

  /// 「弹幕设置」级联打开标记：更多面板收起后再开设置面板。
  bool _pendingDanmakuSettings = false;

  /// 「字体大小」级联打开标记：官方 `jm3.t0.m()` 同款——更多面板收起后
  /// 再开字号弹层（`nm3.e`）。
  bool _pendingFontScale = false;

  /// 通用播放器（非短剧）没有底栏当前档，「视频设置」里留一行倍速入口，
  /// 点它级联开档位弹层——与字号/弹幕设置同款「先收面板再开弹层」。
  bool _pendingRatePicker = false;

  /// 「清晰度」同款级联标记（底栏没有当前档可点时，面板里留入口行）。
  bool _pendingQualityPicker = false;

  /// 底栏「倍速」文字此刻是否在场，与 `_buildStage` 的 `showTextActions`
  /// **同一组判据**，但直接由布局状态推出，不读「上一帧 build 的缓存值」：
  /// 分屏切换与面板打开挨着发生时，缓存值可能落后一帧，造成底栏与面板
  /// 两边都没有倍速入口。分屏（compact）走自己的紧凑条，这里恒为 false。
  bool get _bottomRateTextVisible {
    final landscape = _windowLandscape;
    final catalogStyle = _catalogStyle && _portraitBrowse;
    return !_splitActive &&
        widget.shortSeries &&
        !_panelOpen &&
        !_overlayOpen &&
        !_locked &&
        !_seeking &&
        ((!landscape && !catalogStyle) || _clearScreen);
  }

  /// 双击按下的位置：官方双击的中带判定需要 y 坐标
  /// （`jq3/x$q.onDoubleTap` 的 44dp..屏高-240dp）。
  Offset? _doubleTapDownPosition;
  bool _desktopVolumeOpen = false;
  late final _desktopVolume = ValueNotifier<double>(
    widget.defaultMute ? 0 : PlayerPanelPreferences.sessionVolumeLevel,
  );

  Future<void> _changeDesktopVolume(double value) async {
    _desktopVolume.value = value;
    try {
      await (widget.onPlaybackVolumeChanged?.call(value) ??
          widget.player?.setVolume(value));
    } catch (_) {
      // The episode may have changed during the platform call.
    }
  }

  KeyEventResult _desktopVolumeKey(FocusNode node, KeyEvent event) {
    if (!_ready ||
        _locked ||
        _routeCovered ||
        _overlayOpen ||
        _panelOpen ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null) {
      return KeyEventResult.ignored;
    }
    return DesktopVolumeControl.handleArrow(event, (up) {
      unawaited(
        _changeDesktopVolume(
          DesktopVolumeControl.step(_desktopVolume.value, up),
        ),
      );
    });
  }

  bool _visible = true;
  bool _seeking = false;
  bool _resumeAfterSeek = false;
  bool _modalOpen = false;
  bool _panelOpen = false;
  bool _statisticsVisible = false;

  /// 面板形态：横屏（短剧全屏）走右侧深色抽屉（`StoryEpisodeDrawer`，
  /// 官方截图第二十三轮），竖屏走白色 bottom sheet（`StoryPlayerPanel`）。
  bool _panelDrawer = false;
  bool _panelDrawerClosing = false;
  Timer? _panelDrawerTimer;
  bool _panelAnimating = false;
  bool _panelWasVisible = false;
  bool _panelHeaderDragging = false;
  bool _fullScreen = false;
  bool get _pictureInPicture => widget.pictureInPictureMode?.value ?? false;

  /// 从 feed 的「横屏钮」进来（[VideoPlayerChrome.openFullScreen]）时，
  /// 首次全屏按横屏处理。用户之后自己切全屏就不再沿用：`openFullScreen`
  /// 是整个页面的入场标记，恒为 true，拿它当方向判据会把竖版片源也
  /// 永久锁成横屏。
  bool _entryLandscape = false;
  Size _viewportSize = Size.zero;

  /// 退出全屏后把窗口钉在竖屏：返回键要回到原来的竖屏分屏页（简介 /
  /// 评论 + 选集）。只放开朝向的话，仍横握的设备会立刻转回横屏右栏，
  /// 看起来像「按返回反而进了横屏选集」。
  bool _portraitPinned = false;

  /// 竖屏钉是否因本页被别的路由盖住而暂停。暂停期间不动系统朝向，回到
  /// 本页再把钉恢复（钉属于播放页，不该锁住 push 出去的页面）。
  bool _portraitPinSuspended = false;

  /// 压在本页上的路由动画（0 = 本页在最上）。
  Animation<double>? _coverAnimation;
  bool _routeCovered = false;

  /// 分屏 ↔ 整屏切换会重建 PageView（父级结构变了），新挂上的 pager
  /// 从 `initialPage` 起算。画面层按 `currentIndex` 选视频、封面层按页
  /// 索引选封面，两者错位就是「声音在播、画面只剩封面」。每次 build
  /// 后对账一次，一帧内拉回当前集。
  bool _pagerSyncScheduled = false;

  /// 视频区尺寸：整屏时等于窗口，分屏时等于视频盒。横滑进度与长按中带
  /// 必须映射到这块区域，而不是整窗（左右分栏时整窗宽度会让进度只走一半）。
  Size _stageSize = Size.zero;

  /// 本次 build 是否走了分屏（手势/面板入口在 build 之后读取）。
  bool _splitActive = false;

  /// 上次确定的片源取向（宽 > 高）：换集时新播放器先是 0×0，auto 档靠它沿用。
  bool? _lastSourceWide;

  /// 用户拖过分隔条后的视频区占比（含分隔条，0..1）。null = 用布局默认值。
  ///
  /// 拖动时不走 `setState`：分屏布局单独监听这个值重排，选集面板、弹幕、
  /// 底栏等不跟着每秒重建几十次。
  final _splitRatio = ValueNotifier<double?>(null);

  /// [_splitRatio] 是在哪套轴向上拖出来的：竖屏上下 = false，横屏左右 =
  /// true。两套默认比例量级不同（竖屏约 0.28、横屏约 0.64），旋转后必须
  /// 丢弃旧轴的比例，否则视频区会缩成一条。
  bool? _splitRatioSideBySide;

  bool? _sidePanelCollapsed;
  bool _bottomPanelCollapsed = false;
  final _splitPanelKey = GlobalKey();
  Size? _splitPanelSize;
  bool _splitPanelSideBySide = false;

  // Wide sources keep their picture area until the user opens the details.
  // Explicit choices survive fullscreen and temporary narrow windows.
  bool get _splitCollapsed => _windowLandscape
      ? _sidePanelCollapsed ??
            (widget.layoutMode == PlayerLayoutMode.auto &&
                (_lastSourceWide ?? true))
      : _bottomPanelCollapsed;

  set _splitCollapsed(bool value) {
    if (_windowLandscape) {
      _sidePanelCollapsed = value;
    } else {
      _bottomPanelCollapsed = value;
    }
  }

  /// 清屏独立于控件自动收起，暂停、切集与旋转均保留本次会话的选择。
  /// Note: 新底栏文字/图标两分支与手势取舍 — 见
  /// .agents/notes/proposed/architecture/2026-09-25-f01-f03-official-evidence.md
  bool _clearScreen = false;

  /// 横屏防误触锁（官方 `fullscreen.b` 单例的本地等价）：锁定后画面手势、
  /// 播放控件、选集/更多面板与清屏全部被吞；退出横屏或关闭锁定配置时解除。
  bool _locked = false;
  bool _lockVisible = true;
  Timer? _lockHideTimer;

  /// 官方 `uk3/c` 的 Lottie 驱动：`op`=20、`fr`=30 → 666ms；锁定时停在
  /// 第 20 帧（`value == 1`），解锁时停在帧 0。
  late final AnimationController _lockController;

  bool _boosting = false;
  bool _paging = false;
  bool _appActive = true;
  bool _resumeOnForeground = false;
  int _panelAnimation = 0;
  int _interaction = 0;
  double _panelRestFraction = .55;
  double _panelMaxFraction = .55;
  List<double> _panelSnapSizes = const [.55];
  double _rate = 1;
  int _rateGeneration = 0;
  Future<void> _systemUiUpdates = Future<void>.value();
  bool _systemUiTouched = false;
  final _orientationDevice = ReaderDevice();
  final _windowOrientation = const PlayerWindowOrientation();
  final _gestureDevice = PlayerGestureDevice();
  Timer? _gestureFeedbackTimer;
  String? _gestureFeedback;
  IconData _gestureIcon = Icons.fast_forward_rounded;
  List<DeviceOrientation>? _playerOrientation;
  bool _usingDramaOrientation = false;

  /// 横滑调进度的起手位置与激活状态。null = 没有进行中的横滑；
  /// `_dragSeekActive` = 已证明是横向主导的拖动（见 [_updateDragSeek]）。
  Offset? _dragSeekOrigin;
  Duration? _dragSeekBasePosition;
  bool _dragSeekActive = false;

  /// 分屏视频盒的上下滑：左半调亮度、右半调音量。档位只走原生窗口/音频
  /// 通道，HUD 用 ValueNotifier 单独刷新，拖动时不重建整个 chrome。
  final ValueNotifier<_GestureHudState?> _gestureHud =
      ValueNotifier<_GestureHudState?>(null);
  _GestureKind _gestureKind = _GestureKind.volume;
  bool _gestureActive = false;
  double? _gestureBase;
  double _gestureDelta = 0;
  double _gestureHeight = 1;
  double? _gestureSent;
  Timer? _gestureHudTimer;
  double? _brightnessLevel;
  double? _volumeLevel;

  /// 设备音量档数（本机 160）。>0 时 HUD 与下发值都落到真实档位，避免
  /// 「连续百分比」和系统离散档位相差一格。
  int _volumeSteps = 0;
  bool _brightnessOverridden = false;
  bool _readingGestureLevels = false;

  /// 原生确认读不到档位（Activity 已销毁等）。之后起手直接提示「暂不可
  /// 用」，不再静默吞掉滑动。
  bool _gestureReadFailed = false;

  /// 横屏整屏进过一次后预读档位的标记：避免每次 build 都打通道。
  bool _gesturePrimed = false;

  /// 分屏手势提示：每次进播放页只出现一次，3.5 秒后自动淡出。
  bool _splitHintShown = false;
  bool _splitHintVisible = false;
  Timer? _splitHintTimer;

  /// 横版片源的全屏方向：manifest 把 `ShortSeriesLandActivity` 锁成
  /// `userLandscape`，横版片源照旧横过来。
  ///
  /// Note: .agents/notes/implemented/bug-fix/2026-10-19-fullscreen-landscape-alignment.md
  static const _fullScreenLandscapeOrientations = [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  /// 竖版片源（短剧主流形态）的全屏方向：铺满竖屏，不强行横过来。
  static const _fullScreenPortraitOrientations = [DeviceOrientation.portraitUp];

  double get _panelFraction => _panelExtent.value;

  /// 视频区宽度：分屏左右分栏时只有左半区，不能用整窗宽度映射进度。
  double get _stageWidth => _stageSize.width > 0
      ? _stageSize.width
      : MediaQuery.sizeOf(context).width;

  /// 遮罩/淡入强度：面板相对静止档的展开比例（0 关 → 1 全开）。
  late final _panelOpacity = Animation<double>.fromValueListenable(
    _panelExtent,
    transformer: (extent) =>
        (extent / math.max(_panelRestFraction, .01)).clamp(0.0, 1.0),
  );
  double get _progressValue {
    final durationMs = math.max(0, widget.duration.inMilliseconds);
    return _seekValue.value ??
        (durationMs > 0
            ? _position.value.inMilliseconds.clamp(0, durationMs) / durationMs
            : 0.0);
  }

  bool get _ready => widget.enabled && (widget.player?.isCreated ?? false);

  /// 片源尺寸是否已就绪。切集瞬间新播放器报 0×0，此时任何「按宽高比」
  /// 的判定都必须沿用现状：`sourceSize` 的 9:16 兜底会把横版片源判成
  /// 竖版，分屏/方向就会在每集开头来回翻一次。
  bool get _sourceKnown {
    final width = widget.player?.videoWidth ?? 0;
    final height = widget.player?.videoHeight ?? 0;
    return width > 0 && height > 0;
  }

  bool get _overlayOpen => _modalOpen || widget.interactionBlocked;
  bool get _playbackRequested =>
      widget.playing ||
      ((widget.player?.playWhenReady ?? false) &&
          !(widget.player?.completed ?? false));

  Size get _videoSize => Size(
    (widget.player?.videoWidth ?? 0).toDouble(),
    (widget.player?.videoHeight ?? 0).toDouble(),
  );

  /// 全屏请求的方向：feed 的「横屏钮」进来（[openFullScreen]）一律横屏；
  /// 其余按片源宽高比，竖版片源铺满竖屏。
  ///
  /// 尺寸未知时返回 null，即不发新请求、保持当前方向。未知在连播切集时
  /// 最常见（新播放器还没解码）：无论按哪边兜底，都会让正在看的方向突然
  /// 翻一下（issue #59 是竖屏兜底造成的回弹）。
  List<DeviceOrientation>? get _fullScreenOrientationsForSource {
    if (_entryLandscape) return _fullScreenLandscapeOrientations;
    final width = widget.player?.videoWidth ?? 0;
    final height = widget.player?.videoHeight ?? 0;
    if (width <= 0 || height <= 0) return null;
    return height > width
        ? _fullScreenPortraitOrientations
        : _fullScreenLandscapeOrientations;
  }

  String get _episodeTitle => widget.episodes.isEmpty
      ? '暂无剧集'
      : widget.episodes[widget.currentIndex].title;
  String get _seriesTitle =>
      widget.title.isEmpty ? _episodeTitle : widget.title;

  String get _episodeNumberLabel =>
      widget.episodes.isNotEmpty &&
          widget.episodes[widget.currentIndex].hasKnownIndex
      ? '第${widget.currentIndex + 1}集'
      : '当前视频';

  bool get _completeCatalogue => hasCompleteEpisodeCatalogue(widget.episodes);

  /// 官方 `wp3/o1.java:301-347` 的 `isSupportShowLandIcon`：
  /// `saasVideoData != null && !saasVideoData.isVertical()`。竖屏剧集
  /// （`vertical == true`）整颗「全屏观看」不渲染；`vertical` 未知时保持
  /// 显示——官方 `EpisodeInfo.vertical` 是 primitive boolean，Gson 缺字段
  /// 即 false，所以「未知即显示」与官方一致。只影响短剧播放页。
  bool get _hideFullscreenPill {
    if (!widget.shortSeries) return false;
    final vertical =
        widget.currentEpisodeVertical ??
        (widget.currentIndex >= 0 &&
                widget.currentIndex < widget.episodes.length
            ? widget.episodes[widget.currentIndex].vertical
            : null);
    return vertical == true;
  }

  @override
  void initState() {
    super.initState();
    _pages = PageController(initialPage: widget.currentIndex);
    _panel.addListener(_panelChanged);
    _listenToPosition();
    widget.pictureInPictureMode?.addListener(_pictureInPictureChanged);
    _attachIosMediaSession();
    WidgetsBinding.instance.addObserver(this);
    _appActive = playbackAppIsActive(WidgetsBinding.instance.lifecycleState);
    _lockController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 666),
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed ||
              status == AnimationStatus.dismissed) {
            final endpoint = _locked ? 1.0 : 0.0;
            if (_lockController.value != endpoint) {
              _lockController.value = endpoint;
            }
          }
        });
    unawaited(_loadRate());
    // 官方 o.W7()：holder 初始化时，若清屏未被反向禁用（O1()）且当前是
    // 旧底栏分支（SingleVideoHolder.F6()：k9()=新栏样式为假、场景默认 1），
    // 进页即清屏（T7(true)）。新栏分支 F6() 恒 false，不清屏；官方的听书
    // 模式条件（T9/is_listen_mode）本客户端不存在。Z5 的「每 holder 一次」
    // = 每个播放页实例一次（initState 天然满足）。旧底栏栏内无出口，
    // 退出走更多面板的「退出清屏」行。
    if (widget.shortSeries &&
        !widget.newPlayerBottomStyle &&
        !widget.hasBanner &&
        !widget.reverseClearScreen) {
      _clearScreen = true;
    }
    // feed 的「横屏钮」只在入场这一次生效；用户之后自己切全屏时不能再
    // 沿用（见 `_entryLandscape`）。
    _entryLandscape = widget.openFullScreen || widget.startFullscreen;
    DramaOrientation.current.addListener(_onDramaOrientationChanged);
    if (!_entryLandscape) _onDramaOrientationChanged();
    if (_entryLandscape) {
      // 官方横屏钮进的是独立横屏 Activity，页面一起来就是横屏全屏，没有
      // 「先竖屏、再点一次」的中间态。这里同等：进页即置全屏态并请求
      // 横屏，随后照常安排控件收起（全屏态下 `_scheduleHide` 不会被
      // 竖屏常驻分支拦住）。
      _fullScreen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_applySystemUi());
        _scheduleHide();
      });
    }
    _scheduleHide();
    _scheduleLockHide();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 「本页被别的路由盖住」用路由自己的 secondaryAnimation 判断：不引入
    // 全局 RouteObserver，测试里的裸 MaterialApp 也能生效。
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(animation, _coverAnimation)) return;
    _coverAnimation?.removeListener(_handleCoverChanged);
    _coverAnimation = animation;
    _coverAnimation?.addListener(_handleCoverChanged);
    _handleCoverChanged();
  }

  @override
  void didUpdateWidget(VideoPlayerChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (isMediaDesktop &&
        (oldWidget.player != widget.player ||
            oldWidget.defaultMute != widget.defaultMute)) {
      _desktopVolume.value = widget.defaultMute
          ? 0
          : PlayerPanelPreferences.sessionVolumeLevel;
    }
    if (oldWidget.shortSeries != widget.shortSeries) {
      _onDramaOrientationChanged();
    }
    if (oldWidget.pictureInPictureMode != widget.pictureInPictureMode) {
      oldWidget.pictureInPictureMode?.removeListener(_pictureInPictureChanged);
      widget.pictureInPictureMode?.addListener(_pictureInPictureChanged);
      _pictureInPictureChanged();
    }
    if (oldWidget.layoutMode != widget.layoutMode) {
      _sidePanelCollapsed = null;
      _bottomPanelCollapsed = false;
    }
    if (oldWidget.player != widget.player) {
      ++_rateGeneration;
      oldWidget.player?.clearDesktopPlaybackHandler(this);
      IosAudioSession.cancelInterruption(_iosMediaOwner);
      widget.player?.iosMediaOwner = _iosMediaOwner;
      widget.player?.iosMediaAction = _handleIosMediaAction;
      _listenToPosition();
      // 切集/切清晰度会替换播放器，触摸锁属于播放页面，需跨集保留。
      _doubleTapGuard?.cancel();
    }
    if (oldWidget.landscapeLockEnabled && !widget.landscapeLockEnabled) {
      _releaseLock();
      _scheduleHide();
    }
    // 清屏态的对账：栏内入口消失（配置翻转）时退出清屏，除非面板行还在
    // ——官方旧底栏手机分支本来就没有栏内入口，出口只在面板行（jm3.a），
    // 只要它可用就不许制造没有出口的状态。
    if (_clearScreen &&
        !_clearScreenConfigured &&
        !_clearScreenPanelAvailable) {
      _clearScreen = false;
      _visible = true;
      _scheduleHide();
    }
    if (!oldWidget.interactionBlocked && widget.interactionBlocked) {
      _endBoost();
      _cancelSeek();
      _cancelLevelGesture(restoreBrightness: true);
      _doubleTapGuard?.cancel();
      _hideTimer?.cancel();
    } else if (oldWidget.interactionBlocked && !widget.interactionBlocked) {
      _visible = true;
      _scheduleHide();
    }
    if (oldWidget.player != widget.player ||
        oldWidget.enabled && !widget.enabled) {
      if (_boosting && oldWidget.player != null) {
        unawaited(oldWidget.player!.setRate(_rate).catchError((Object _) {}));
      }
      ++_interaction;
      _seeking = false;
      _seekValue.value = null;
      _resumeAfterSeek = false;
      _resumeOnForeground = false;
      _boosting = false;
      _dragSeekOrigin = null;
      _dragSeekBasePosition = null;
      _dragSeekActive = false;
      _cancelLevelGesture(restoreBrightness: true);
      _doubleTapGuard?.cancel();
    }
    if (_ready && (oldWidget.player != widget.player || !oldWidget.enabled)) {
      unawaited(_loadRate());
      if (_fullScreen) unawaited(_applySystemUi());
    }
    if (oldWidget.currentIndex != widget.currentIndex) {
      _ensurePagerOnCurrent();
    }
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.playing != widget.playing ||
        oldWidget.transientPlaybackGap != widget.transientPlaybackGap ||
        oldWidget.player != widget.player) {
      final keepVisibility =
          widget.transientPlaybackGap &&
          (_fullScreen || (_windowLandscape && !_splitActive));
      if (!keepVisibility &&
          ((!widget.playing && !_seeking) || !widget.enabled)) {
        _visible = true;
      }
      _scheduleHide();
    }
    if (oldWidget.enabled && !widget.enabled) {
      unawaited(IosAudioSession.stop(owner: _iosMediaOwner));
    }
    if (oldWidget.player != widget.player ||
        oldWidget.enabled != widget.enabled) {
      _bindDesktopPlayback();
    }
    if ((!oldWidget.playing && widget.playing ||
            !oldWidget.enabled && widget.enabled ||
            oldWidget.player != widget.player) &&
        (widget.player?.playWhenReady ?? false) &&
        widget.enabled &&
        _iosMediaArmed) {
      IosAudioSession.claim(
        owner: _iosMediaOwner,
        onAction: _handleIosMediaAction,
      );
    }
    if (oldWidget.playing != widget.playing ||
        oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.duration != widget.duration ||
        oldWidget.enabled != widget.enabled ||
        oldWidget.player != widget.player ||
        oldWidget.episodes.length != widget.episodes.length) {
      _publishIosMedia(force: true);
    }
  }

  @override
  void dispose() {
    widget.player?.clearDesktopPlaybackHandler(this);
    widget.pictureInPictureMode?.removeListener(_pictureInPictureChanged);
    _detachIosMediaSession();
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _doubleTapGuard?.cancel();
    _lockHideTimer?.cancel();
    _panelDrawerTimer?.cancel();
    _gestureHudTimer?.cancel();
    _gestureFeedbackTimer?.cancel();
    _splitHintTimer?.cancel();
    _gestureHud.dispose();
    unawaited(_gestureDevice.dispose());
    if (isMediaDesktop) _desktopVolume.dispose();
    // 手势调过亮度才需要还原：没调过就别去动系统亮度。
    if (_brightnessOverridden && !_harmonyLevels) {
      unawaited(PlaybackGestureLevels.resetBrightness());
    }
    _lockController.dispose();
    _pages.dispose();
    _panel.dispose();
    _panelExtent.dispose();
    _splitRatio.dispose();
    _coverAnimation?.removeListener(_handleCoverChanged);
    _coverAnimation = null;
    unawaited(_positionSubscription?.cancel());
    unawaited(_playWhenReadySubscription?.cancel());
    _position.dispose();
    _seekValue.dispose();
    if (_boosting && widget.player != null) {
      unawaited(widget.player!.setRate(_rate).catchError((Object _) {}));
    }
    DramaOrientation.current.removeListener(_onDramaOrientationChanged);
    if (_systemUiTouched) {
      // 离开播放页要把「退出全屏后钉竖屏」一起放开，否则后面的页面
      // 会被一起锁在竖屏。
      unawaited(
        _systemUiUpdates.then((_) => _restoreSystemUi(releasePin: true)),
      );
    } else if (_usingDramaOrientation) {
      // 从未进全屏时只交还方向，不改下一页的系统栏。
      _queueSystemUi(() => _orientationDevice.syncOrientation(null));
    }
    super.dispose();
  }

  void _pictureInPictureChanged() {
    if (!mounted) return;
    if (_pictureInPicture) {
      PlayerToast.hide();
      _hideTimer?.cancel();
      _endBoost();
      _cancelSeek(resume: false);
      _gestureHudTimer?.cancel();
      _gestureActive = false;
      _gestureBase = null;
      _gestureHud.value = null;
      _statisticsVisible = false;
      if (_panelOpen) {
        ++_panelAnimation;
        _panelAnimating = false;
        _panelDrawerTimer?.cancel();
        _panelDrawerClosing = false;
        _panelOpen = false;
        _panelExtent.value = 0;
        _panelWasVisible = false;
        _panelHeaderDragging = false;
      }
      if (_modalOpen) {
        _pendingDanmakuSettings = false;
        _pendingFontScale = false;
        _pendingRatePicker = false;
        _pendingQualityPicker = false;
        unawaited(Navigator.maybePop(context));
      }
    }
    setState(() {});
    if (!_pictureInPicture) _scheduleHide();
  }

  void _listenToPosition() {
    unawaited(_positionSubscription?.cancel());
    unawaited(_playWhenReadySubscription?.cancel());
    final player = widget.player;
    _bindDesktopPlayback();
    _pendingSeek = null;
    _position.value = player?.position ?? Duration.zero;
    // The native 200ms ticks belong to the timeline only. In particular, they
    // must not rebuild the episode pager, description or the video texture.
    _positionSubscription = player?.positionStream.listen((position) {
      if (mounted && identical(widget.player, player)) {
        _position.value = position;
        _publishIosMedia();
      }
    });
    _playWhenReadySubscription = player?.playWhenReadyStream.listen((playing) {
      if (!mounted || !identical(widget.player, player)) return;
      if (playing && _iosMediaArmed) {
        IosAudioSession.claim(
          owner: _iosMediaOwner,
          onAction: _handleIosMediaAction,
        );
      }
      _publishIosMedia(force: true);
      setState(() {});
    });
  }

  void _bindDesktopPlayback() {
    final player = widget.player;
    if (!isMediaDesktop || player == null) return;
    if (widget.enabled) {
      player.setDesktopPlaybackHandler(this, _handleDesktopPlayback);
    } else {
      player.clearDesktopPlaybackHandler(this);
    }
  }

  Future<void> _handleDesktopPlayback() async {
    if (!mounted || !_ready) return;
    _resumeOnForeground = false;
    _cancelSeek(resume: false);
    _endBoost();
    final interaction = ++_interaction;
    await _control((player) async {
      if (player.playWhenReady) {
        await player.pause();
      } else {
        if (player.completed) await player.seek(Duration.zero);
        if (!mounted ||
            widget.player != player ||
            interaction != _interaction ||
            !_ready) {
          return;
        }
        await player.play();
      }
    });
  }

  Future<void> _loadRate() async {
    final generation = _rateGeneration;
    try {
      final rate =
          widget.restoredPlaybackRate ??
          await PlayerPreferences.loadPlaybackRate();
      if (!mounted || generation != _rateGeneration) return;
      setState(() => _rate = rate);
      await _control((player) => player.setRate(_boosting ? 2 : rate));
    } catch (_) {}
  }

  Future<void> _control(Future<void> Function(NativePlayer) operation) async {
    final player = widget.player;
    if (player == null || !_ready) return;
    try {
      await operation(player);
      if (mounted && widget.player == player) _publishIosMedia(force: true);
    } catch (error) {
      if (mounted && widget.player == player && _ready) widget.onError(error);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` 只是瞬态打断（下拉通知栏/控制中心/分屏呼出）：应用仍在
    // 前台可见，播放继续；只有 hidden/paused/detached 才表示真正离场。
    if (state == AppLifecycleState.inactive && !isWindowsDesktop) {
      _endBoost();
      _cancelSeek();
      _cancelLevelGesture(restoreBrightness: true);
      return;
    }
    final active = playbackAppIsActive(state) || _pictureInPicture;
    if (!active && _appActive) {
      _appActive = false;
      ++_interaction;
      // 「刚才想播吗」现读播放器，不用 [VideoPlayerChrome.playing] 属性：
      // 桌面 chrome 直接暂停播放器、不经宿主会话，该属性（会话的 playing
      // 通知器，靠 playWhenReady 事件重算）可能还停在暂停前的值，拿它
      // 记账会在回到前台时把用户的手动暂停误恢复。移动端的暂停都经会话
      // 中介，现读结果与旧记账一致。
      final resumePlayer = widget.player;
      _resumeOnForeground =
          _ready &&
          ((resumePlayer?.playing ?? false) ||
              ((resumePlayer?.playWhenReady ?? false) &&
                  !(resumePlayer?.completed ?? false)) ||
              (_seeking && _resumeAfterSeek));
      _cancelSeek(resume: false);
      _endBoost();
      _cancelLevelGesture(restoreBrightness: true);
      _doubleTapGuard?.cancel();
      _hideTimer?.cancel();
      final backgroundRequest = widget.onBackgroundPlaybackRequested;
      if (backgroundRequest == null) {
        IosAudioSession.cancelInterruption(_iosMediaOwner);
        unawaited(_control((player) => player.pause()));
      } else {
        final interaction = _interaction;
        unawaited(() async {
          var continues = false;
          try {
            continues = await backgroundRequest();
          } catch (_) {}
          if (!mounted ||
              _appActive ||
              interaction != _interaction ||
              resumePlayer != widget.player) {
            return;
          }
          if (continues) {
            _resumeOnForeground = false;
          } else {
            await _control((player) => player.pause());
          }
        }());
      }
    } else if (active && !_appActive) {
      _appActive = true;
      if (_resumeOnForeground) unawaited(_control((player) => player.play()));
      _resumeOnForeground = false;
      // 回到前台时系统可能已把系统栏放回来；全屏仍在就重新隐藏（#176）。
      if (_fullScreen && !_routeCovered) {
        _queueSystemUi(() async {
          if (!mounted || !_fullScreen || _routeCovered) return;
          await PlayerSystemUi.hide();
        });
      }
      _scheduleHide();
    }
  }

  @override
  Widget build(BuildContext context) => DisplaySafeBackground(
    color: Colors.black,
    child: _buildPlatformChrome(context),
  );

  Widget _buildPlatformChrome(BuildContext context) =>
      AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Colors.black,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
        child: isMediaDesktop
            ? Focus(
                autofocus: true,
                skipTraversal: true,
                onKeyEvent: _desktopVolumeKey,
                child: MouseRegion(
                  onHover: (_) {
                    if (_locked || _clearScreen || _desktopVolumeOpen) return;
                    if (!_visible) setState(() => _visible = true);
                    _scheduleHide();
                  },
                  child: _buildChrome(context),
                ),
              )
            : _buildChrome(context),
      );

  Widget _buildChrome(BuildContext context) {
    // 官方字号档（`jk3/b`：标准 1.0/大号 1.15/超大号 1.3）作用在播放页
    // UI 文本上：外层 scaler 再乘档位系数。弹幕层在内部单独还原外层
    // scaler（弹幕有自己的字号配置，官方 `ShortSeriesScaleTextView`
    // 也不覆盖弹幕）。弹出的 sheet 走根 Navigator 的 overlay，不受此作用域影响。
    final outerScaler = MediaQuery.textScalerOf(context);
    final scaledScaler = TextScaler.linear(
      outerScaler.scale(14) * ShortSeriesFontScale.scale / 14,
    );
    final media = (_fullScreen && !_routeCovered)
        ? StableSystemInsetsScope.rawMediaQueryOf(context)
        : MediaQuery.of(context);
    return PopScope(
      canPop: !_panelOpen && !_fullScreen,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          if (_fullScreen) {
            _queueSystemUi(() => _restoreSystemUi(releasePin: true));
          }
          return;
        }
        if (_panelOpen || _fullScreen) unawaited(_back());
      },
      child: MediaQuery(
        data: media.copyWith(textScaler: scaledScaler),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final insets = MediaQuery.paddingOf(context);
              final window = constraints.biggest;
              final wasWide = _windowLandscape;
              final resized = _viewportSize != window;
              _viewportSize = window;
              if (resized) {
                // 首帧与每次旋转：`_scheduleHide` 的常驻判据要读窗口宽高，
                // initState 里 `_viewportSize` 还是 0，只能等布局落地后按
                // 新朝向重排一次收起计时（横屏底条不能一直压在画面上）。
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  _scheduleHide();
                  if (wasWide && !_windowLandscape && !_splitActive) {
                    _endBoost();
                    _cancelSeek();
                    _cancelLevelGesture(restoreBrightness: true);
                  }
                });
                if (widget.showPictureInPictureButton) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) widget.onPictureInPictureLayoutChanged?.call();
                  });
                }
              }
              // 分屏（短剧）：视频盒与下半区 / 右侧栏共用同一份 chrome 状态。
              // 全屏时永远回到沉浸式整屏（官方「全屏观看」是独立横屏 Activity）。
              final split = _shouldUseSplit(window, insets);
              _syncSplitState(split);
              if (split) {
                return _buildSplit(
                  context,
                  window: window,
                  insets: insets,
                  outerScaler: outerScaler,
                );
              }
              return Stack(
                fit: StackFit.expand,
                children: [
                  _buildStage(
                    context,
                    window: window,
                    insets: insets,
                    compact: false,
                    outerScaler: outerScaler,
                  ),
                  if (widget.splitPanel != null && _splitPanelSize != null)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      width: _splitPanelSize!.width,
                      height: _splitPanelSize!.height,
                      child: _retainedSplitPanel(
                        context,
                        sideBySide: _splitPanelSideBySide,
                        hidden: true,
                        outerScaler: outerScaler,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 视频区（整屏或分屏上半区/左半区）。`compact` = 分屏里的独立视频盒：
  /// 只保留画面手势与紧凑控制条，不渲染竖屏信息层、选集条、右栏与旧进度层。
  Widget _buildStage(
    BuildContext context, {
    required Size window,
    required EdgeInsets insets,
    required bool compact,
    required TextScaler outerScaler,
  }) {
    _stageSize = window;
    // 分屏 ↔ 整屏会重建 PageView；每次进入视频区都确认 pager 在当前集。
    _ensurePagerOnCurrent();
    // 分屏视频盒没有全屏/面板语义：`compact` 下所有朝向判定都按竖屏形态走，
    // 面板展开比例固定 0（盒子里不缩画面）。
    //
    // 横屏形态只看窗口宽高，不跟 `_fullScreen` 绑定：设备横置（包括没点
    // 「全屏观看」、只是把手机横过来）时，竖屏信息层/右栏铺在宽屏上会互相
    // 压住，就是「横屏 UI 混乱不对齐」。全屏只是额外加了沉浸式与转向请求。
    final landscape = !compact && window.width > window.height;
    // 横屏整屏的上下滑要先拿到设备档位：进横屏时预读一次（分屏在
    // `_syncSplitState` 里同样预读），第一下滑动就能接着当前亮度/音量走。
    // 鸿蒙读亮度等于占用窗口亮度租约，只在真正起手时读。
    if (landscape &&
        !_harmonyLevels &&
        !_gesturePrimed &&
        !_gestureReadFailed) {
      _gesturePrimed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_readGestureLevels());
      });
    }
    final layout = PlayerVideoLayout.calculate(
      window: window,
      insets: insets,
      videoSize: _videoSize,
      fit: VideoFit.contain,
      panelFraction: compact ? 0 : _panelFraction,
      restingPanelFraction: compact ? 0 : _panelRestFraction,
      fullScreen: _fullScreen || landscape,
      compact: compact,
    );
    final durationMs = math.max(0, widget.duration.inMilliseconds);
    final unobstructed = !_panelOpen && !_overlayOpen;
    // 退出横屏运行时解锁：官方 Activity 销毁时用 EXIST_LAND_ACTIVITY
    // 复位全局锁态，本地没有独立 Activity，只能在布局里对账。
    if (_locked && !landscape) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_isLandscape) setState(_releaseLock);
      });
    }
    // 旋出横屏时识别器被摘掉，拖拽可能收不到 onEnd：把手势态与 HUD 清掉，
    // 免得下次进横屏看到上一轮的残留档位。
    if (!landscape &&
        !compact &&
        (_gestureActive ||
            _gestureHud.value != null ||
            _gestureFeedback != null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _splitActive || _windowLandscape) return;
        _cancelLevelGesture(restoreBrightness: true);
      });
    }
    // 锁定时官方整条控件/清屏链路被吞（fullscreen/d.H6() 与
    // jq3/x.q 的 B4()/G6() 早退），只留锁按钮本身。
    final showChrome = unobstructed && !_clearScreen && !_locked;
    final controls = _visible && showChrome && !_seeking;
    final portraitSeries = widget.shortSeries && !compact && !landscape;
    // 「竖屏浏览态」= 竖窗口 + 未进全屏（见 [_portraitBrowse]）。所有竖屏
    // 常驻件统一读这一个判据，不再各自拼 `!landscape && !_fullScreen`。
    final portraitBrowse = _portraitBrowse;
    final catalogStyle = portraitBrowse && _catalogStyle;
    // 竖屏「常驻」形态下单击切播放（官方行为）；但竖屏里进了全屏后控件
    // 会收起，单击必须能把控件叫回来——否则是一个没有出口的隐藏态。
    // 分屏视频盒单击只切控件，播放/暂停交给命中更准的紧凑条。
    final tapTogglesPlayback =
        !compact && widget.shortSeries && (portraitBrowse || _clearScreen);
    final canPage =
        !compact &&
        unobstructed &&
        !_seeking &&
        !_boosting &&
        !_locked &&
        !landscape;
    // 短剧横屏底条（批次四）：官方 `c0i.xml` + `cw7.xml` 的形态，
    // 替换通用运输条在此朝向的全部残留（prev/±10/全屏钮）。
    final landscapeBar = !compact && widget.shortSeries && landscape;
    // 自动收起保留信息区，清屏则统一隐藏；计时器不是清屏状态来源。
    // 竖屏全屏例外：用户点「全屏观看」要的是整块画面，收起后连信息带
    // 一起隐藏（否则剧名/选集/全屏按钮会一直钉在画面上，issue #59）。
    final bandVisible =
        portraitBrowse &&
        widget.shortSeries &&
        _ready &&
        !_visible &&
        !_seeking &&
        showChrome;
    // 热评只在信息区可见时出现；新栏采用截图中的无底色信息行。
    final hotBar =
        portraitBrowse &&
        widget.shortSeries &&
        !_locked &&
        !_clearScreen &&
        !_seeking &&
        widget.hotComments.isNotEmpty &&
        (controls || bandVisible);
    // 底栏当前档（「倍速」文字）是否在场：判据与视频设置的入口行共用
    // [_bottomRateTextVisible]，不再各自维护一份、也不跨帧缓存。
    // 竖屏全屏是沉浸态：文字操作行随控件一起收起，否则 3 秒后仍钉在
    // 画面上（issue #59 的另一半症状）。横屏全屏不能挡——那里没有
    // `_portraitControls`，清屏后「恢复」只剩这一处出口；清屏态本身也
    // 必须留出口（见 [_toggleControls] 的同一条不变量）。
    final showTextActions =
        _bottomRateTextVisible &&
        (!_fullScreen || landscape || _clearScreen || controls);
    final statisticsVideo = PlayerVideoLayout.calculate(
      window: window,
      insets: insets,
      videoSize: _videoSize,
      fit: compact
          ? VideoFit.contain
          : PlayerVideoLayout.fitFor(
              fillScreen: widget.fillScreen,
              fullScreen: _fullScreen || landscape,
              windowed: _isWindowed(window),
            ),
      panelFraction: compact ? 0 : _panelFraction,
      restingPanelFraction: compact ? 0 : _panelRestFraction,
      fullScreen: _fullScreen || landscape,
      compact: compact,
    ).video;
    final statisticsViewport = layout.viewport.intersect(
      Rect.fromLTRB(
        insets.left,
        insets.top +
            (landscape ? _landscapeTopBarHeight : _portraitTopBarHeight),
        window.width - insets.right,
        window.height - insets.bottom - (compact ? 76 : (landscape ? 80 : 0)),
      ),
    );
    // 旧底栏清屏/还原只在 pad 配置开启时出现（`jj3/i.java:620-637`）。
    // 手机旧栏项序「清晰度 / 倍速」（bom.xml），清晰度仅多档流在场。
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerCancel: (_) {
            _cancelSeek();
            _endBoost();
            _cancelActiveLevelGesture();
          },
          child: GestureDetector(
            key: const ValueKey('video-surface'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            // 官方 G6()：锁定后触摸只切换锁按钮的可见性。
            onTap: () {
              if (!unobstructed) return;
              if (_locked) {
                _refreshLockVisibility();
              } else if (!(_doubleTapGuard?.isActive ?? false)) {
                tapTogglesPlayback ? _togglePlayback() : _toggleControls();
              }
            },
            onDoubleTapDown: (details) =>
                _doubleTapDownPosition = details.localPosition,
            // Note: 官方短剧双击从不切播放，`video_landscape_style_609`
            // 是点赞皮肤键（原挪用已删）— 见
            // .agents/notes/implemented/bug-fix/2026-09-27-playlet-evidence-flips.md
            onDoubleTap: () {
              if (!unobstructed) return;
              if (_locked) {
                _refreshLockVisibility();
              } else if (portraitSeries) {
                // DoubleTapGestureRecognizer 已吞掉这两次单击；竖屏不再额外
                // 屏蔽 800ms，否则双击后的正常单击会无法唤出/收起控制条。
                if (!_ready || _seeking || _paging) return;
                final position = _doubleTapDownPosition;
                if (position == null || window.width <= 0) return;
                final third = window.width / 3;
                // 未分屏竖屏仅中间双击切播放，左右双击按产品决定不做。
                if (position.dx >= third &&
                    position.dx <= window.width - third) {
                  _togglePlayback();
                }
              } else if (!widget.shortSeries && !compact && !landscape) {
                _togglePlayback();
              } else {
                // 分屏与短剧横屏保留原有三区双击：中间切播放，左/右 ±10s。
                // 官方 jq3/x$q.onDoubleTap 只在中带隐藏控制条、从不切
                // 播放；实测反馈要求双击能暂停/快进快退，这里按通用
                // 播放器手势处理。
                if (_windowLandscape) _guardDoubleTap();
                final position = _doubleTapDownPosition;
                final width = window.width;
                if (_clearScreen || position == null || width <= 0) return;
                final third = width / 3;
                if (position.dx < third) {
                  if (!_ready) return;
                  if (widget.duration > Duration.zero) _seekBy(-10);
                } else if (position.dx > width - third) {
                  if (!_ready) return;
                  if (widget.duration > Duration.zero) _seekBy(10);
                } else {
                  _togglePlayback();
                }
              }
            },
            onHorizontalDragStart: _startDragSeek,
            onHorizontalDragUpdate: _updateDragSeek,
            onHorizontalDragEnd: _endDragSeek,
            onHorizontalDragCancel: _cancelDragSeek,
            // 分屏视频盒与横屏整屏的竖直翻页都已关闭（canPage == false），
            // 上下滑改为左半区调亮度、右半区调音量；竖屏整屏不注册这两个
            // 识别器，竖直翻页照旧。
            onVerticalDragStart: compact || landscape
                ? (details) => _startGesture(details, window)
                : null,
            onVerticalDragUpdate: compact || landscape ? _updateGesture : null,
            onVerticalDragEnd: compact || landscape
                ? (_) => _endGesture()
                : null,
            onVerticalDragCancel: compact || landscape ? _endGesture : null,
            // 官方长按分两支（jq3/x.java:2250-2252）：横向中心带
            // （K6():2690-2711，竖屏 50%/横屏 33% 宽，Y 不限）命中且
            // y7() 处理成功 → 打开「show_more_panel_from_long_click」
            // 的更多面板；带外（或非短剧）才是倍速覆盖层。
            onLongPressStart: (details) {
              if (_locked) {
                _refreshLockVisibility();
                return;
              }
              // 横屏长按全宽都是倍速：中心带的更多面板会挡住正在看的画面。
              if (!_windowLandscape &&
                  widget.shortSeries &&
                  _inLongPressBand(details.localPosition.dx)) {
                if (!_seeking && !_paging) _showSettingsPanel();
                return;
              }
              _startBoost();
            },
            onLongPressEnd: (_) => _endBoost(),
            onLongPressCancel: _endBoost,
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.depth != 0) return false;
                if (notification is ScrollStartNotification) {
                  _paging = true;
                  _hideTimer?.cancel();
                  widget.onPagingChanged?.call(true);
                } else if (notification is ScrollEndNotification) {
                  _paging = false;
                  widget.onPagingChanged?.call(false);
                  _scheduleHide();
                  _ensurePagerOnCurrent();
                }
                return false;
              },
              child: PageView.builder(
                key: const ValueKey('episode-pager'),
                controller: _pages,
                scrollDirection: Axis.vertical,
                physics: canPage
                    ? const ClampingScrollPhysics()
                    : const NeverScrollableScrollPhysics(),
                itemCount: math.max(1, widget.episodes.length),
                onPageChanged: (index) => unawaited(_selectEpisode(index)),
                itemBuilder: (context, index) => Stack(
                  key: ValueKey('episode-page-$index'),
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Colors.black),
                    if (index == widget.currentIndex)
                      _positionVideo(
                        window: window,
                        insets: insets,
                        fitVideo: _ready,
                        compact: compact,
                        child: SizedBox(
                          key: const ValueKey('video-frame'),
                          child: widget.child,
                        ),
                      )
                    else
                      _positionVideo(
                        window: window,
                        insets: insets,
                        compact: compact,
                        child: PlayerCover(
                          url: widget.coverUrl,
                          label: widget.episodes[index].title,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!_pictureInPicture) ...[
          // 缓冲转圈由宿主（PlayerPage 的 `PlayerLoadingFeedback`）统一渲染，再加会叠两个。
          // 弹幕层：官方在竖屏画面内滚动，锁屏/清屏时隐藏
          // （container/l.java 的渲染参数未取证，这里只放已证时间轴语义）。
          if (widget.shortSeries &&
              widget.danmakuEnabled &&
              !_locked &&
              !_clearScreen &&
              (widget.danmakuChanges != null || widget.danmaku.isNotEmpty))
            Positioned(
              // 竖屏顶栏（返回键 / 集数那一行）压在画面上：整层从它下沿
              // 开始，第一轨才不会盖住返回键（SafeArea 会再叠状态栏）。
              // 横屏弹幕铺满整窗、轨道按屏高排密度，不让位；分屏的视频
              // 盒不是竖屏浏览态，同样保持原样。
              left: 0,
              right: 0,
              top: landscape || compact ? 0 : _portraitTopBarHeight,
              bottom: 0,
              child: SafeArea(
                // 横屏画面按整窗居中，弹幕轨道也铺满整窗：让开左挖孔会把整条
                // 轨道（包括居中的弹幕）右移一截，和画面中线错开。
                left: !landscape,
                right: !landscape,
                bottom: false,
                child: KeyedSubtree(
                  key: ObjectKey(widget.player),
                  // 弹幕不受官方字号档影响（弹幕有自己的字号配置）：
                  // 还原外层 textScaler。
                  child: MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: outerScaler),
                    child: ListenableBuilder(
                      listenable: Listenable.merge([widget.danmakuChanges]),
                      builder: (context, _) => widget.danmaku.isEmpty
                          ? const SizedBox.shrink()
                          : PlayletDanmakuLayer(
                              key: const ValueKey('player-danmaku-layer'),
                              entries: widget.danmaku,
                              position: _position,
                              rate: _boosting ? 2 : _rate,
                              // 官方横屏飞行 12000ms、竖屏 10000ms。分屏视频盒即使宽
                              // 扁（竖屏片源按 4:3 切盒）也不是横屏播放：判据必须是
                              // 设备朝向，否则竖屏分屏会误用横屏飞行时长与轨道密度。
                              landscape:
                                  landscape ||
                                  MediaQuery.orientationOf(context) ==
                                      Orientation.landscape,
                              settings: widget.danmakuSettings,
                              playing:
                                  _ready &&
                                  widget.playing &&
                                  !(widget.player?.buffering ?? false) &&
                                  _appActive &&
                                  !_seeking &&
                                  !_dragSeekActive,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          // 「左右滑动可调整进度」首次引导（`@string/cha`，距底 138dp，
          // `o.java K6` 的引导层）。分屏视频盒太矮，不叠加引导层。
          if (!compact && widget.showSeekHint && showChrome && widget.enabled)
            Positioned(
              left: 0,
              right: 0,
              bottom: insets.bottom + 138,
              child: IgnorePointer(
                child: Center(
                  child: DecoratedBox(
                    decoration: const BoxDecoration(color: Color(0xCC222222)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: const [
                          Icon(Icons.swap_horiz, size: 16, color: Colors.white),
                          SizedBox(width: 4),
                          Text(
                            '左右滑动可调整进度',
                            style: TextStyle(fontSize: 14, color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (controls) ...[
            _topBar(insets, landscape: landscape),
            if (portraitBrowse && !catalogStyle) _rightBar(insets),
          ],
          if (catalogStyle && (controls || bandVisible))
            _portraitControls(
              insets: insets,
              videoBottom: layout.video.intersect(layout.viewport).bottom,
              controls: controls,
              hotBar: hotBar,
            ),
          // 信息层/选集胶囊压在进度条与画面之上，但必须保持transport在
          // 其上方（Stack 后者在上）：通用播放器的运输条按钮不能被信息
          // 层的渐变 Container 挡住点击。
          if (!compact &&
              ((!catalogStyle && !landscape && (controls || bandVisible)) ||
                  showTextActions))
            Positioned(
              left: insets.left,
              right: insets.right,
              bottom:
                  insets.bottom +
                  (widget.shortSeries ? (landscape ? 16 : 56) : 96),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (portraitBrowse && (controls || bandVisible))
                    _information(showPill: controls, showBook: bandVisible),
                  // 官方热评胶囊在信息面板下方（\`e0.java:2136-2161\` 的
                  // "below_abstract" 位），只在有热评时出现。
                  if (!landscape && hotBar)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: PlayletHotCommentBar(
                        comments: widget.hotComments,
                        onTap: widget.onHotCommentTap,
                        // 官方 sel&&vis：页面不可见或被弹层遮挡即停表。
                        active: _appActive && !_overlayOpen && !_panelOpen,
                      ),
                    ),
                  // 标题/原著卡排在操作行上方，文字放大时也不占它的点击区。
                  if (showTextActions)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _screenTexts(),
                      ),
                    ),
                ],
              ),
            ),
          if (portraitBrowse && (controls || bandVisible))
            _catalogBar(insets, compact: catalogStyle),
          // 短剧竖屏全屏没有横屏底条，出口只剩顶栏返回（3 秒后随控件收起）；
          // 补一个控件可见时的显式「退出全屏」，位置沿用进度条下方那条贴底的
          // 窄带（`insets.bottom + 8`）。通用播放器的运输条自带同名按钮，排除。
          if (widget.shortSeries &&
              !landscape &&
              _fullScreen &&
              controls &&
              _ready)
            Positioned(
              right: insets.right + 16,
              bottom: insets.bottom + 8,
              child: _fullscreenPill(),
            ),
          // 官方播放页（`apf.xml`）竖屏没有运输条；运输条只剩通用
          // 播放器（详情页影视）在用，短剧两个朝向都不走它。
          if (!compact && controls && _ready && !widget.shortSeries)
            _transport(insets, landscape),
          if (landscapeBar && _ready && showChrome && (_visible || _seeking))
            _landscapeBar(insets),
          // 右侧黑边里的「下一集」卡：只在画面居中完整显示、黑边够宽时出现
          // （B站横屏同款；番茄官方横屏没有这一项）。
          if (landscapeBar && _ready && showChrome && (_visible || _seeking))
            _nextEpisodeCard(window: window, insets: insets),
          if (!compact &&
              (_visible || _seeking || bandVisible) &&
              showChrome &&
              _ready &&
              !landscapeBar)
            Positioned(
              // Controls leave this Stack while seeking. Keep the outer
              // layer keyed so the active drag recognizer survives that
              // sibling change until the finger is released.
              key: const ValueKey('video-seek-layer'),
              left: insets.left + (catalogStyle ? 16 : 12),
              right: insets.right + (catalogStyle ? 16 : 12),
              // 新栏的 30dp 进度触区止于选集/清屏的 48dp 触区上沿。
              bottom:
                  insets.bottom +
                  (catalogStyle ? 60 : (widget.shortSeries ? 41 : 60)),
              child: RepaintBoundary(
                child: ListenableBuilder(
                  listenable: _timeline,
                  builder: (context, child) => StorySeekBar(
                    key: const ValueKey('video-seek'),
                    value: _progressValue,
                    enabled: durationMs > 0,
                    seeking: _seeking,
                    onStart: _startSeek,
                    onChanged: (value) => _seekValue.value = value,
                    onEnd: (value) => unawaited(_finishSeek(value)),
                    onCancel: _cancelSeek,
                    trackWidth: catalogStyle ? 4 : 2,
                    progressColor: widget.shortSeries
                        ? const Color(0xFFFA6725)
                        : Colors.white,
                    trackColor: widget.shortSeries
                        ? const Color(0x4DFFFFFF)
                        : Colors.white24,
                  ),
                ),
              ),
            ),
          // 暂停态只留官方截图里的半透明大三角（第十七轮对齐）；原先
          // 三角下的「00:00 / 05:03」时间文字是通用播放器遗产——官方
          // 布局里没有任何暂停浮层的时间文字（`apktool/res/layout/cjc.xml`
          // 只有铺满的进度/手势/空注入容器），已删（对照文档 §27）。
          if (_ready &&
              !_playbackRequested &&
              showChrome &&
              _visible &&
              !_seeking)
            Positioned.fromRect(
              rect: layout.viewport,
              child: IgnorePointer(
                child: Center(
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 86,
                    color: Colors.white.withValues(alpha: .2),
                  ),
                ),
              ),
            ),
          if (_seeking)
            Center(
              child: IgnorePointer(
                child: ListenableBuilder(
                  listenable: _timeline,
                  builder: (context, child) => Text(
                    '${_time(Duration(milliseconds: (durationMs * _progressValue).round()))} / ${_time(widget.duration)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      shadows: [Shadow(blurRadius: 8)],
                    ),
                  ),
                ),
              ),
            ),
          if (_boosting)
            Positioned(
              // 顶栏行高随字号长高（与 `_topBar` 同源），芯片挂在它下面。
              top: insets.top + _landscapeTopBarHeight + 8,
              left: 0,
              right: 0,
              child: const Center(
                child: IgnorePointer(child: Chip(label: Text('2× 加速中'))),
              ),
            ),
          // 分屏盒没有面板语义（见 `_buildStage` 开头）：不拦会随 stage 换父级重建、双 attach。
          if (_panelOpen && _panelDrawer && !compact) ...[
            // 横屏右侧抽屉（官方截图第二十三轮）：200ms 滑入滑出 + 0.5 遮罩，点遮罩/✕/返回键关闭。
            Positioned.fill(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: _panelDrawerClosing ? 0.0 : 1.0),
                duration: const Duration(milliseconds: 200),
                builder: (context, t, _) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(_closePanel()),
                  child: ColoredBox(
                    key: const ValueKey('story-panel-scrim'),
                    color: Color.fromRGBO(0, 0, 0, 0.5 * t),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: PlayerSidePanel.widthFor(window.width),
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: _panelDrawerClosing ? 0.0 : 1.0),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                builder: (context, t, child) => FractionalTranslation(
                  translation: Offset(1 - t, 0),
                  child: Opacity(opacity: t, child: child!),
                ),
                child: StoryEpisodeDrawer(
                  onOpenRelatedSeries: widget.onOpenRelatedSeries == null
                      ? null
                      : _openRelatedSeries,
                  episodes: widget.episodes,
                  currentIndex: widget.currentIndex,
                  playingIndex:
                      widget.playingIndex ??
                      (_ready ? widget.currentIndex : null),
                  playing:
                      (widget.player?.playWhenReady ?? widget.playing) &&
                      !(widget.player?.completed ?? false),
                  watched: widget.watchedEpisodes,
                  onSelectEpisode: (index) {
                    unawaited(_closePanel());
                    unawaited(_selectEpisode(index));
                  },
                  onClose: () => unawaited(_closePanel()),
                ),
              ),
            ),
          ],
          if (_panelOpen && !_panelDrawer && !compact) ...[
            // 官方弹层遮罩：dim 0.5、随面板开合淡入淡出、点遮罩关闭
            // （`AnimationBottomDialog.java:312-316,604`）。
            Positioned.fill(
              child: ListenableBuilder(
                listenable: _panel,
                builder: (context, _) {
                  final strength = _panelOpacity.value;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => unawaited(_animatePanel(0)),
                    child: ColoredBox(
                      key: const ValueKey('story-panel-scrim'),
                      color: Color.fromRGBO(0, 0, 0, 0.5 * strength),
                    ),
                  );
                },
              ),
            ),
            Positioned(
              // 兄弟层增删会让无 key 的面板层同帧重建，controller 被 attach 两次。
              key: const ValueKey('story-panel-layer'),
              top: insets.top,
              left: insets.left,
              right: insets.right,
              bottom: 0,
              // 官方进出场 200ms 位移+淡入（`:268-337`）：位移由 sheet extent 承担，
              // 透明度跟随进度；child 提升避免每个 extent tick 重建面板子树（0-rebuild 断言）。
              child: NotificationListener<ScrollNotification>(
                onNotification: _onPanelScroll,
                child: FadeTransition(
                  opacity: _panelOpacity,
                  child: DraggableScrollableSheet(
                    controller: _panel,
                    initialChildSize: 0,
                    minChildSize: 0,
                    maxChildSize: _panelMaxFraction,
                    snap: true,
                    snapSizes: _panelSnapSizes,
                    shouldCloseOnMinExtent: false,
                    builder: (context, scroll) => StoryPlayerPanel(
                      onOpenRelatedSeries: widget.onOpenRelatedSeries == null
                          ? null
                          : _openRelatedSeries,
                      seriesTitle: widget.seriesTitle,
                      seriesCover: widget.seriesCover,
                      episodeLabel: widget.episodeLabel,
                      // 选集面板头部箭头与播放页标题行同一路跳转
                      // （官方详情入口）。
                      onOpenSeries: widget.onOpenSeriesDetail,
                      relateBook: widget.relateBook,
                      onOpenRelateBook: widget.onOpenRelateBook,
                      scrollController: scroll,
                      episodes: widget.episodes,
                      currentIndex: widget.currentIndex,
                      playingIndex:
                          widget.playingIndex ??
                          (_ready ? widget.currentIndex : null),
                      playing:
                          (widget.player?.playWhenReady ?? widget.playing) &&
                          !(widget.player?.completed ?? false),
                      watched: widget.watchedEpisodes,
                      onSelectEpisode: (index) {
                        unawaited(_animatePanel(0));
                        unawaited(_selectEpisode(index));
                      },
                      onDragStart: _startPanelDrag,
                      onDragUpdate: (details) =>
                          _dragPanel(details, layout.availableHeight),
                      onDragEnd: _endPanelDrag,
                      onDragCancel: () => _endPanelDrag(DragEndDetails()),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (_statisticsVisible && !statisticsViewport.isEmpty)
            Positioned.fromRect(
              rect: PlayerStatisticsOverlay.placement(
                viewport: statisticsViewport,
                video: statisticsVideo,
              ),
              child: PlayerStatisticsOverlay(
                player: widget.player,
                position: _position,
                duration: widget.duration,
                playbackRate: _rate,
                currentIndex: widget.currentIndex,
                episodeLabel: _episodeNumberLabel,
                active: !_routeCovered,
                loadSample: widget.loadSample,
                displaySize: statisticsVideo.intersect(layout.viewport).size,
                onClose: () => setState(() => _statisticsVisible = false),
              ),
            ),
          _lockButton(window, insets),
          // 分屏视频盒的底部紧凑条：时间/进度 + 播放/下一集/倍速/全屏。
          if (compact && _ready && showChrome && (_visible || _seeking))
            _compactBar(),
          // 上下滑亮度/音量的档位 HUD：用独立 notifier 刷新，拖动期间不重建
          // 画面与控件。
          if (compact || landscape)
            ValueListenableBuilder<_GestureHudState?>(
              valueListenable: _gestureHud,
              builder: (context, state, _) => state == null
                  ? const SizedBox.shrink()
                  : _gestureHudOverlay(state),
            ),
          if ((compact || landscape) &&
              (_dragSeekActive || _gestureFeedback != null))
            _gestureFeedbackOverlay(window),
          // 首次进分屏的手势提示：Tab 下划线不是唯一线索，横滑与上下滑都
          // 需要一次明确说明；3.5 秒后自动淡出，不挡控件。
          if (compact) _splitHintOverlay(),
        ],
      ],
    );
  }
}
