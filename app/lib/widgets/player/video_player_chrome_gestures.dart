part of '../video_player_chrome.dart';

/// 分屏视频盒上下滑手势的作用对象。
enum _GestureKind { brightness, volume }

/// 手势 HUD 的状态：类型 + 当前档位（0..1）。
class _GestureHudState {
  const _GestureHudState(this.kind, this.value, {this.unavailable = false});

  final _GestureKind kind;
  final double value;

  /// 原生读不到设备档位（Activity 未附着等）。此时手势无法生效，HUD 改成
  /// 「暂不可用」，不能让用户以为滑动被吞了。
  final bool unavailable;
}

extension _VideoPlayerChromeGestures on _VideoPlayerChromeState {
  void _scheduleHide() {
    _hideTimer?.cancel();
    // 官方竖屏新底栏播放页没有整层隐藏控件的定时器（apf.xml/cjc.xml 链路
    // 取证：顶栏、全屏观看、信息区、选集栏常驻，右栏淡出只跟追剧/点赞状态
    // 走；淡出仅随面板滑出 o.g6(1-f2) 与清屏发生）。此前的 3s 自动收起是
    // 推断值（f01-f08 总表:117「官方自动收起计时值未定位」），按官方行为
    // 让该形态常驻；通用播放器与横屏保留原计时。
    //
    // 「竖屏」按窗口宽高判（`_windowLandscape`），与布局层同源：设备横置
    // 却未点「全屏观看」时也是横屏底条，必须照常 3s 收起，否则控件会一直
    // 压在画面上。
    //
    // 例外：竖屏里点了「全屏观看」时设备没有转向，但用户要的就是沉浸，
    // 控件必须能收起——否则只会把按钮文案换成「退出全屏」，画面一点没变
    // （issue #59）。
    if (widget.shortSeries &&
        _catalogStyle &&
        !_windowLandscape &&
        !_fullScreen &&
        !_splitActive) {
      return;
    }
    if (_desktopVolumeOpen ||
        !_visible ||
        !_ready ||
        _clearScreen ||
        _locked ||
        !_appActive ||
        !widget.playing ||
        _seeking ||
        _dragSeekOrigin != null ||
        _dragSeekActive ||
        _overlayOpen ||
        _panelOpen ||
        _boosting ||
        _paging) {
      return;
    }
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _setState(() => _visible = false);
    });
  }

  /// 官方 `fullscreen/d.G6()`：已锁定时把锁按钮的自动隐藏排在 5 秒后；
  /// 未锁定时不排（锁按钮随控件条一起显示/隐藏）。
  void _scheduleLockHide() {
    _lockHideTimer?.cancel();
    if (!_locked || !widget.landscapeLockEnabled) return;
    _lockHideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _locked) _setState(() => _lockVisible = false);
    });
  }

  /// 官方 `d.K6`：点锁按钮就切换锁定状态，锁定时重新计时，解锁时立即
  /// 恢复可见；锁本身不改变播放状态。
  void _toggleLock() {
    if (!_isLandscape || _panelOpen || _overlayOpen || _clearScreen) return;
    ++_interaction;
    _endBoost();
    _cancelSeek();
    _cancelLevelGesture(restoreBrightness: true);
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    final lock = !_locked;
    _setState(() {
      _locked = lock;
      _lockVisible = true;
      _visible = true;
    });
    // 官方 \`uk3/c.j(z)\`：锁 → 从第 20 帧反向播到 0；解锁 → 从 0 正向播到
    // 第 20 帧，结束后停在对应端点。
    if (lock) {
      _lockController.reverse(from: 1);
    } else {
      _lockController.forward(from: 0);
    }
    _scheduleLockHide();
    if (!lock) _scheduleHide();
  }

  void _guardDoubleTap() {
    _doubleTapGuard?.cancel();
    // 官方 VideoGestureDetectLayout.java:162 在双击后 800ms 内吞掉单击。
    _doubleTapGuard = Timer(const Duration(milliseconds: 800), () {});
  }

  /// 按官方 `H6()` 自动隐藏规则同步锁按钮可见性（`getCurrentViewVisible`
  /// 为真就隐藏，否则显示）。
  void _refreshLockVisibility() {
    if (!_locked) return;
    if (_lockVisible) {
      _lockHideTimer?.cancel();
      _setState(() => _lockVisible = false);
    } else {
      _setState(() => _lockVisible = true);
      _scheduleLockHide();
    }
  }

  /// 退出横屏或关闭锁定配置时解锁；播放器替换不改变页面的触摸锁。
  void _releaseLock() {
    _lockHideTimer?.cancel();
    if (_locked) _visible = true;
    _locked = false;
    _lockVisible = true;
    _lockController.stop();
    _lockController.value = 0;
  }

  void _toggleControls() {
    // 控件显隐不退出清屏；短剧清屏时单击画面仍走播放/暂停。
    if (_clearScreen) return;
    if (_panelOpen || _overlayOpen || _seeking || _boosting || _paging) return;
    _setState(() => _visible = !_visible);
    if (_visible) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  /// 官方 `o.H1(z)`：`func_reverse_of_clear_screen_v691.reverse` 为真时
  /// 整个清屏入口不可用；`b7()` 取当前持有者的 `yp3.k.b()`，本地等价是
  /// 「播放器就绪」。新底栏文字行与旧底栏图标都走这一个入口。
  /// 官方 `o.H1()` 的门是 `!O1() || !yp3.k.a()`：前者是清屏反转配置，
  /// 后者是「这个持有者允许清屏」。它**不要求视频已就绪**——加载中就退不出
  /// 清屏会制造一个没有出口的状态，所以本地不把 `_ready` 放进门里。
  bool get _clearScreenConfigured =>
      !widget.reverseClearScreen &&
      (widget.newPlayerBottomStyle ||
          widget.hasBanner ||
          widget.padNewBottomStyle);

  bool get _clearScreenAvailable => _clearScreenConfigured && !_locked;

  /// 更多面板「清屏播放/退出清屏」行的门（官方 `oi3/k.G()`：只看
  /// `FuncReverseOfClearScreen.reverse`，与底栏样式无关）。旧底栏手机分支
  /// 栏内没有清屏入口，面板行就是官方给的全部出口。非短剧的通用面板不
  /// 消费这个回调，行本身只出现在短剧面板里。
  bool get _clearScreenPanelAvailable => !widget.reverseClearScreen && !_locked;

  bool get _catalogStyle =>
      widget.shortSeries && (widget.newPlayerBottomStyle || widget.hasBanner);

  /// 沿用官方独立清屏状态；新底栏文字入口 vs 旧底栏图标的互斥分支见
  /// .agents/notes/proposed/architecture/2026-09-25-f01-f03-official-evidence.md §1。
  /// 守门用面板级的 `_clearScreenPanelAvailable`：旧底栏手机分支没有栏内
  /// 入口，但官方面板行仍可切换（jm3.a），守门不能把那条官方出口堵死。
  void _setClearScreen(bool clear) {
    if (!_clearScreenPanelAvailable) return;
    _endBoost();
    _cancelSeek();
    _cancelLevelGesture(restoreBrightness: true);
    _doubleTapGuard?.cancel();
    ++_interaction;
    _hideTimer?.cancel();
    _setState(() {
      _clearScreen = clear;
      _visible = true;
    });
    if (!clear) _scheduleHide();
  }

  /// 横滑调进度：以落指时的播放位置为基准，按相对横向位移预览目标；
  /// 拖动期间不发原生 seek，松手时由 [_endDragSeek] 提交最终位置。
  ///
  /// start 只记起点不 seek：竖直翻页不可用时（横屏、面板打开等），单击/
  /// 长按识别器会因移动放弃，竞技场可能把**纯竖直滑动**判给水平识别器
  /// （未达横向阈值也会判胜，`onlyAcceptDragOnThreshold` 默认 false）。
  /// 是否真是横滑由 [_updateDragSeek] 用横向主导的位移判定。
  void _startDragSeek(DragStartDetails details) {
    if (!_ready ||
        !_appActive ||
        _locked ||
        _panelOpen ||
        _overlayOpen ||
        _seeking ||
        widget.duration <= Duration.zero) {
      return;
    }
    _endBoost();
    ++_interaction;
    _hideTimer?.cancel();
    _dragSeekOrigin = details.localPosition;
    // 上一次 seek 还没落地时接着它的目标算，连续横滑才能累加。
    _dragSeekBasePosition =
        _pendingSeek ?? widget.player?.position ?? _position.value;
    _dragSeekActive = false;
  }

  void _updateDragSeek(DragUpdateDetails details) {
    final origin = _dragSeekOrigin;
    if (origin == null) return;
    final dx = details.localPosition.dx - origin.dx;
    final dy = details.localPosition.dy - origin.dy;
    if (!_dragSeekActive) {
      if (dx.abs() < kTouchSlop || dx.abs() < dy.abs()) return;
      _setState(() => _dragSeekActive = true);
      widget.onSeekHintConsumed?.call();
    }
    final fraction = _dragFraction(dx);
    _seekValue.value = fraction;
  }

  void _endDragSeek(DragEndDetails details) {
    final hadDrag = _dragSeekOrigin != null || _dragSeekActive;
    final fraction = _dragSeekActive
        ? (_seekValue.value ?? _dragFraction(0))
        : null;
    _dragSeekOrigin = null;
    _dragSeekBasePosition = null;
    if (fraction == null) {
      if (hadDrag) _scheduleHide();
      return;
    }
    _setState(() => _dragSeekActive = false);
    _scheduleHide();
    final target = Duration(
      milliseconds: (widget.duration.inMilliseconds * fraction).round(),
    );
    _pendingSeek = target;
    unawaited(() async {
      await _control((player) => player.seek(target));
      if (_pendingSeek == target) _pendingSeek = null;
      // 横滑仅在收尾时发送并上报最终目标。
      widget.onSeeked?.call(target);
      // 期间已开始下一次横滑时，不能清掉它的预览。
      if (mounted && !_seeking && !_dragSeekActive) _seekValue.value = null;
    }());
    if (widget.showSeekHint) widget.onSeekHintConsumed?.call();
  }

  void _cancelDragSeek() {
    final hadDrag = _dragSeekOrigin != null || _dragSeekActive;
    _dragSeekOrigin = null;
    _dragSeekBasePosition = null;
    if (_dragSeekActive) {
      _setState(() => _dragSeekActive = false);
    }
    if (!_seeking) _seekValue.value = null;
    if (hadDrag) _scheduleHide();
  }

  double _dragFraction(double dx) {
    final width = _stageWidth;
    final durationMs = widget.duration.inMilliseconds;
    if (width <= 0 || durationMs <= 0) return 0;
    final baseMs = (_dragSeekBasePosition ?? _position.value).inMilliseconds;
    // 横屏 / 分屏里一屏宽最多对应两分钟，长片也能精确拖到位。
    final spanMs = _splitActive || _windowLandscape
        ? math.min(durationMs, 120000)
        : durationMs;
    final targetMs = (baseMs + dx / width * spanMs).round().clamp(
      0,
      durationMs,
    );
    return targetMs / durationMs;
  }

  void _togglePlayback() {
    IosAudioSession.cancelInterruption(_iosMediaOwner);
    if (!_ready ||
        !_appActive ||
        _locked ||
        _panelOpen ||
        _overlayOpen ||
        _seeking ||
        _paging) {
      return;
    }
    _endBoost();
    _cancelSeek();
    final interaction = ++_interaction;
    final pause = _playbackRequested;
    unawaited(
      _control((player) async {
        if (pause) {
          await player.pause();
        } else {
          if (player.completed) {
            await player.seek(Duration.zero);
            // 播完重播回零也是一次最终 seek（官方 seekTo 的 ON_SEEK_FINISH）。
            widget.onSeeked?.call(Duration.zero);
          }
          if (!mounted ||
              widget.player != player ||
              interaction != _interaction ||
              !_appActive ||
              !_ready) {
            return;
          }
          await player.play();
        }
      }),
    );
    _setState(() => _visible = true);
    _scheduleHide();
  }

  void _startSeek(double value) {
    if (!_ready) return;
    _endBoost();
    ++_interaction;
    _hideTimer?.cancel();
    _resumeAfterSeek = _playbackRequested;
    _setState(() {
      _seeking = true;
      _seekValue.value = value;
    });
    unawaited(_control((player) => player.pause()));
  }

  Future<void> _finishSeek(double value) async {
    final player = widget.player;
    if (player == null || !_seeking) return;
    final interaction = _interaction;
    final target = Duration(
      milliseconds: (widget.duration.inMilliseconds * value.clamp(0.0, 1.0))
          .round(),
    );
    try {
      await player.seek(target);
      if (!mounted || widget.player != player || interaction != _interaction) {
        return;
      }
      // 进度条拖动的收尾 seek：只报真正落盘的目标。
      widget.onSeeked?.call(target);
      if (_resumeAfterSeek && _appActive && _ready) await player.play();
    } catch (error) {
      if (mounted && widget.player == player && interaction == _interaction) {
        widget.onError(error);
      }
    } finally {
      if (mounted && widget.player == player && interaction == _interaction) {
        _setState(() {
          _seeking = false;
          _seekValue.value = null;
        });
        _scheduleHide();
      }
    }
  }

  void _cancelSeek({bool resume = true}) {
    final wasDragging = _dragSeekActive;
    final hadDrag = _dragSeekOrigin != null || wasDragging;
    _dragSeekOrigin = null;
    _dragSeekBasePosition = null;
    _dragSeekActive = false;
    if (!_seeking) {
      _seekValue.value = null;
      if (wasDragging && mounted) _setState(() {});
      // 起手时停掉了自动收起，中断时要重新计时，否则控件一直留在画面上。
      if (hadDrag) _scheduleHide();
      return;
    }
    ++_interaction;
    final shouldResume = resume && _resumeAfterSeek && _appActive;
    _setState(() {
      _seeking = false;
      _seekValue.value = null;
    });
    if (shouldResume) unawaited(_control((player) => player.play()));
    _scheduleHide();
  }

  void _seekBy(int seconds) {
    // 未就绪时不发 seek：播放器尚未 create，native seek 会丢，
    // 但 onSeeked/_pendingSeek 先写了就会污染后续的相对 seek。
    if (!_ready || !_appActive || _locked || _panelOpen || _overlayOpen) return;
    _cancelSeek();
    ++_interaction;
    final base = _pendingSeek ?? _position.value;
    final milliseconds = (base.inMilliseconds + seconds * 1000).clamp(
      0,
      math.max(0, widget.duration.inMilliseconds),
    );
    final target = Duration(milliseconds: milliseconds.toInt());
    if (_splitActive || _windowLandscape) {
      _showGestureFeedback(
        '${seconds < 0 ? '快退' : '快进'} ${seconds.abs()}秒 · ${_time(target)}',
        seconds < 0 ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
      );
    }
    // Remember the optimistic target before awaiting the native seek so the
    // next relative tap accumulates on top of it.
    _pendingSeek = target;
    // ±10s 的目标在点击时就已确定，直接上报；连续快进按累计目标取数。
    widget.onSeeked?.call(target);
    // 控制条隐藏时侧边 seek 没有任何视觉反馈：先亮起控制条
    // （进度条随位置更新），再按原计时收起。
    if (mounted) _setState(() => _visible = true);
    unawaited(
      _control((player) async {
        try {
          await player.seek(target);
        } finally {
          if (identical(widget.player, player) && _pendingSeek == target) {
            _pendingSeek = null;
          }
        }
      }),
    );
    _scheduleHide();
  }

  void _startBoost() {
    if (!_ready ||
        !_appActive ||
        _locked ||
        !widget.playing ||
        _seeking ||
        _paging ||
        _panelOpen ||
        _overlayOpen) {
      return;
    }
    _hideTimer?.cancel();
    if (HapticPreferences.instance.value) {
      HapticFeedback.lightImpact();
    }
    _setState(() => _boosting = true);
    unawaited(_control((player) => player.setRate(2)));
  }

  /// 官方 K6() 的横向中心带：竖屏取屏宽 50%、横屏取 33%（J6()），
  /// Y 方向不限。dx 是 Flutter 逻辑像素，与官方 dp 同单位可直接比较。
  bool _inLongPressBand(double dx) {
    final width = _stageSize.width > 0 ? _stageSize.width : _viewportSize.width;
    final height = _stageSize.height > 0
        ? _stageSize.height
        : _viewportSize.height;
    if (width <= 0) return false;
    // 中带比例只看视频区本身是否宽：横屏整屏、左右分栏的视频盒都取 33%；
    // 竖屏整屏、上下分栏（盒子可能是宽扁裁切）保持 50%。
    final wide = height > 0 && width > height;
    final factor = wide ? 0.33 : 0.5;
    final start = width * (1 - factor) / 2;
    return dx >= start && dx <= width - start;
  }

  /// 上下滑手势的起手：左半边调亮度、右半边调音量。
  ///
  /// 两种形态会走到这里：分屏视频盒（竖直翻页已禁用）与横屏整屏
  /// （`canPage == false`；番茄官方横屏没有这两个手势，按 B站 横屏补齐）。
  /// 竖屏整屏不注册识别器，竖直翻页照旧。
  void _startGesture(DragStartDetails details, Size stage) {
    if ((!_splitActive && !_windowLandscape) ||
        !_ready ||
        !_appActive ||
        _panelOpen ||
        _overlayOpen ||
        _locked ||
        _seeking ||
        _boosting ||
        stage.width <= 0) {
      return;
    }
    _gestureKind = details.localPosition.dx < stage.width / 2
        ? _GestureKind.brightness
        : _GestureKind.volume;
    _gestureBase = _gestureKind == _GestureKind.brightness
        ? _brightnessLevel
        : _harmonyLevels
        ? widget.player?.volume
        : _volumeLevel;
    // 上一轮已经确认原生读不到档位：给一次明确反馈后放弃这次手势，避免
    // 用户反复滑动却毫无反馈。
    if (_gestureBase == null && _gestureReadFailed && !_harmonyLevels) {
      _showGestureUnavailable(_gestureKind);
      return;
    }
    _gestureActive = true;
    _gestureDelta = 0;
    _gestureHeight = math.max(stage.height, 1);
    _gestureSent = null;
    _gestureHudTimer?.cancel();
    if (_gestureBase == null) {
      unawaited(_readGestureLevels());
    } else {
      _gestureHud.value = _GestureHudState(_gestureKind, _gestureBase!);
    }
  }

  void _updateGesture(DragUpdateDetails details) {
    if (!_gestureActive) return;
    _gestureDelta -= details.primaryDelta ?? 0;
    _applyGestureLevel();
  }

  void _applyGestureLevel() {
    final base = _gestureBase;
    if (base == null) return;
    // 亮度与原生侧同一下限：窗口亮度 0 等于关屏，原生夹在 0.02，
    // HUD 也必须从 2% 起，不能显示「0% 但画面没到最暗」。
    final floor = _gestureKind == _GestureKind.brightness ? .02 : 0.0;
    var value = (base + _gestureDelta / _gestureHeight).clamp(floor, 1.0);
    if (_gestureKind == _GestureKind.volume && _volumeSteps > 0) {
      // 设备音量是离散档位（本机 160 档）：先把值落到真实档位，HUD 与
      // 下发值才和系统音量面板一致，不会出现「37% 其实是第 59 档」。
      value = (value * _volumeSteps).round() / _volumeSteps;
    }
    _gestureHud.value = _GestureHudState(_gestureKind, value);
    if (_gestureKind == _GestureKind.brightness) {
      _brightnessLevel = value;
    } else {
      _volumeLevel = value;
    }
    // 通道按步进节流：拖动一帧一次 MethodChannel 会把掉帧带进画面。音量
    // 用「一个真实档位」做阈值——阈值比档位大时，HUD 已经跳到下一档而系统
    // 还没收到，仍会差 1 档；亮度保持 1% 步进。
    final threshold = _gestureKind == _GestureKind.volume && _volumeSteps > 0
        ? .9 / _volumeSteps
        : .01;
    if (_gestureSent != null && (value - _gestureSent!).abs() < threshold) {
      return;
    }
    _gestureSent = value;
    _sendGestureLevel(_gestureKind, value);
  }

  void _endGesture() {
    if (!_gestureActive) return;
    _gestureActive = false;
    final value = _gestureHud.value?.value;
    // 收尾补齐最后一档：拖动中的 1% 节流可能吞掉终点值。
    if (value != null &&
        (_gestureSent == null || (value - _gestureSent!).abs() > .0001)) {
      _sendGestureLevel(_gestureKind, value);
    }
    _gestureSent = null;
    _gestureBase = null;
    _gestureDelta = 0;
    _gestureHudTimer?.cancel();
    _gestureHudTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _gestureHud.value = null;
    });
  }

  /// HarmonyOS 只改播放窗口亮度与播放器自身音量，不碰系统设置，也不需要
  /// 额外权限；其余平台沿用上游的原生档位通道。
  bool get _harmonyLevels => defaultTargetPlatform == TargetPlatform.ohos;

  Future<({double brightness, double volume, int volumeSteps})?>
  _readHarmonyLevels() async {
    final brightness = await _gestureDevice.begin();
    if (brightness == null) return null;
    return (
      brightness: brightness,
      volume: widget.player?.volume ?? 1,
      volumeSteps: 0,
    );
  }

  void _sendGestureLevel(_GestureKind kind, double value) {
    final brightness = kind == _GestureKind.brightness;
    if (brightness) _brightnessOverridden = true;
    if (!_harmonyLevels) {
      unawaited(
        brightness
            ? PlaybackGestureLevels.setBrightness(value)
            : PlaybackGestureLevels.setVolume(value),
      );
      return;
    }
    final player = widget.player;
    unawaited(() async {
      var applied = false;
      try {
        if (brightness) {
          applied = await _gestureDevice.setBrightness(value);
        } else if (player != null) {
          await player.setVolume(value);
          applied = true;
        }
      } catch (_) {}
      if (applied || !mounted || player != widget.player) return;
      // 已被取消的手势不再补报失败。
      if (_gestureHud.value?.kind != kind) return;
      if (brightness) _brightnessLevel = null;
      _gestureActive = false;
      _showGestureUnavailable(kind);
    }());
  }

  /// 面板、锁屏、切后台等打断手势时收起 HUD；HarmonyOS 同时交还窗口亮度。
  void _cancelLevelGesture({bool restoreBrightness = false}) {
    _gestureActive = false;
    _gestureBase = null;
    _gestureSent = null;
    _gestureDelta = 0;
    _gestureHudTimer?.cancel();
    _gestureHud.value = null;
    _gestureFeedbackTimer?.cancel();
    if (_gestureFeedback != null) {
      _gestureFeedback = null;
      if (mounted) _setState(() {});
    }
    if (restoreBrightness && _harmonyLevels) {
      _brightnessLevel = null;
      _brightnessOverridden = false;
      _gesturePrimed = false;
      unawaited(_gestureDevice.suspend());
    }
  }

  void _cancelActiveLevelGesture() {
    // A recognizer also cancels when a tap, hold or horizontal drag wins.
    if (!_gestureActive) return;
    _cancelLevelGesture(
      restoreBrightness: _gestureKind == _GestureKind.brightness,
    );
  }

  void _showGestureFeedback(String message, IconData icon) {
    _gestureFeedbackTimer?.cancel();
    _setState(() {
      _gestureFeedback = message;
      _gestureIcon = icon;
    });
    _gestureFeedbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) _setState(() => _gestureFeedback = null);
    });
  }

  /// 横屏 / 分屏里横滑的目标时间，以及双击快进快退的提示。
  Widget _gestureFeedbackOverlay(Size window) => Positioned.fill(
    child: IgnorePointer(
      child: Center(
        child: Container(
          key: const ValueKey('player-gesture-feedback'),
          constraints: BoxConstraints(
            maxWidth: math.max(0.0, window.width - 48),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xCC000000),
            borderRadius: BorderRadius.circular(8),
          ),
          child: ValueListenableBuilder<double?>(
            valueListenable: _seekValue,
            builder: (context, seek, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _dragSeekActive ? Icons.swap_horiz_rounded : _gestureIcon,
                  color: Colors.white,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    _dragSeekActive
                        ? '${_time(widget.duration * (seek ?? 0))} / ${_time(widget.duration)}'
                        : _gestureFeedback ?? '',
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  /// 原生读不到档位时的反馈：HUD 显示一次「亮度/音量暂不可用」。
  void _showGestureUnavailable(_GestureKind kind) {
    _gestureHudTimer?.cancel();
    _gestureHud.value = _GestureHudState(kind, 0, unavailable: true);
    _gestureHudTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) _gestureHud.value = null;
    });
  }

  /// 读一次设备档位并缓存。起手时缓存还没读到的话，读完按已积累的位移
  /// 补算一次，不让第一下滑动白费。
  Future<void> _readGestureLevels() async {
    if (_readingGestureLevels) return;
    _readingGestureLevels = true;
    final levels = _harmonyLevels
        ? await _readHarmonyLevels()
        : await PlaybackGestureLevels.read();
    _readingGestureLevels = false;
    if (!mounted) return;
    if (_harmonyLevels && !_gestureActive && !_brightnessOverridden) {
      // 亮度租约到手前手势已结束：立即归还，不留下无人使用的租约。
      unawaited(_gestureDevice.suspend());
      return;
    }
    _gestureReadFailed = levels == null;
    if (levels == null) {
      // 手势进行中读失败：立刻反馈，不要停在「滑了没反应」的状态。
      if (_gestureActive && _gestureBase == null) {
        _gestureActive = false;
        _showGestureUnavailable(_gestureKind);
      }
      return;
    }
    _volumeSteps = levels.volumeSteps;
    _brightnessLevel = levels.brightness;
    _volumeLevel = levels.volume;
    if (!_gestureActive || _gestureBase != null) return;
    _gestureBase = _gestureKind == _GestureKind.brightness
        ? _brightnessLevel
        : _volumeLevel;
    if (_gestureBase == null) return;
    _applyGestureLevel();
  }

  void _endBoost() {
    if (!_boosting) return;
    _setState(() => _boosting = false);
    unawaited(_control((player) => player.setRate(_rate)));
    _scheduleHide();
  }
}
