part of '../video_player_chrome.dart';

/// Windows 桌面端专属的 [VideoPlayerChrome] 轻量宿主状态。
///
/// 仅承接桌面真正需要的能力：路由覆盖可见性、全局媒体键绑定、窗口前后台
/// 自动暂停/恢复与倍速持久化；不分配移动端 `PageController`、手势/分屏/锁屏
/// 动画控制器、iOS 媒体会话或重复的进度流订阅。
class _WindowsVideoChromeHostState extends State<VideoPlayerChrome>
    with WidgetsBindingObserver {
  int _rateGeneration = 0;
  int _interaction = 0;
  bool _appActive = true;
  bool _resumeOnForeground = false;

  Animation<double>? _coverAnimation;
  bool _routeCovered = false;

  bool get _ready => widget.enabled && widget.player != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appActive = playbackAppIsActive(WidgetsBinding.instance.lifecycleState);
    _bindDesktopPlayback();
    unawaited(_loadRate());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
    if (oldWidget.player != widget.player) {
      ++_rateGeneration;
      oldWidget.player?.clearDesktopPlaybackHandler(this);
    }
    if (oldWidget.player != widget.player ||
        oldWidget.enabled && !widget.enabled) {
      ++_interaction;
      _resumeOnForeground = false;
    }
    if (_ready && (oldWidget.player != widget.player || !oldWidget.enabled)) {
      unawaited(_loadRate());
    }
    if (oldWidget.player != widget.player ||
        oldWidget.enabled != widget.enabled) {
      _bindDesktopPlayback();
    }
  }

  @override
  void dispose() {
    widget.player?.clearDesktopPlaybackHandler(this);
    WidgetsBinding.instance.removeObserver(this);
    _coverAnimation?.removeListener(_handleCoverChanged);
    _coverAnimation = null;
    super.dispose();
  }

  void _handleCoverChanged() {
    final covered = (_coverAnimation?.value ?? 0) > 0;
    if (covered == _routeCovered) return;
    if (mounted) {
      setState(() => _routeCovered = covered);
    } else {
      _routeCovered = covered;
    }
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
      await _control((player) => player.setRate(rate));
    } catch (_) {}
  }

  Future<void> _control(Future<void> Function(NativePlayer) operation) async {
    final player = widget.player;
    if (player == null || !_ready) return;
    try {
      await operation(player);
    } catch (error) {
      if (mounted && widget.player == player && _ready) widget.onError(error);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = playbackAppIsActive(state);
    if (!active && _appActive) {
      _appActive = false;
      ++_interaction;
      final resumePlayer = widget.player;
      _resumeOnForeground =
          _ready &&
          ((resumePlayer?.playing ?? false) ||
              ((resumePlayer?.playWhenReady ?? false) &&
                  !(resumePlayer?.completed ?? false)));
      unawaited(_control((player) => player.pause()));
    } else if (active && !_appActive) {
      _appActive = true;
      if (_resumeOnForeground) unawaited(_control((player) => player.play()));
      _resumeOnForeground = false;
    }
  }

  Future<void> _handleRateSelected(double rate) async {
    ++_rateGeneration;
    await PlayerPreferences.savePlaybackRate(rate);
    if (widget.onPlaybackRateChanged case final changed?) {
      await changed(rate);
    } else {
      await _control((player) => player.setRate(rate));
    }
  }

  @override
  Widget build(BuildContext context) => DesktopVideoChrome(
    configuration: widget,
    routeVisible: !_routeCovered,
    onRateSelected: _handleRateSelected,
    onVolumeSelected: widget.onPlaybackVolumeChanged,
  );
}
