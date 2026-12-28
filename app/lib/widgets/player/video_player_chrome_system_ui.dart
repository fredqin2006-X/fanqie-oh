part of '../video_player_chrome.dart';

/// 竖屏顶栏行高：返回键与集数那一行。顶栏容器与弹幕层顶部让位共用这一份。
const _portraitTopBarHeight = 44.0;

extension _VideoPlayerChromeSystemUi on _VideoPlayerChromeState {
  Future<void> _back() async {
    if (_panelOpen) {
      await _closePanel();
    } else if (_fullScreen) {
      // 返回键的语义是「退出横屏、回到原来的竖屏页」，不是「留在横屏」。
      await _toggleFullScreen(backToPortrait: true);
    } else {
      await Navigator.maybePop(context);
    }
  }

  Future<void> _toggleFullScreen({bool backToPortrait = false}) async {
    _endBoost();
    _cancelSeek();
    _cancelLevelGesture(restoreBrightness: true);
    _doubleTapGuard?.cancel();
    // 用户手动切形态后，入场时的「强制横屏」不再生效。
    _entryLandscape = false;
    // 官方在 Activity 退出横屏时无条件解锁（`EXIST_LAND_ACTIVITY`）。
    if (_fullScreen) _releaseLock();
    final leavingFullScreen = _fullScreen;
    _setState(() {
      _fullScreen = !_fullScreen;
      // 全屏里控件会 3 秒收起；退出后回到竖屏浏览态，`_scheduleHide` 的
      // 常驻分支不再排计时，`_visible` 停在 false 就是「半套 UI」：顶栏、
      // 右栏与「全屏观看」入口全都不见了。退出时把控件带回来。
      if (leavingFullScreen) _visible = true;
    });
    // 收起计时必须排在系统 UI / 转向请求之前：`setPreferredOrientations`
    // 在设备拒绝转向或平台通道没响应时可能长期不返回，排在后面就等于永不
    // 收起——issue #59 的症状正是「点了全屏观看，控件一直钉在画面上」。
    _scheduleHide();
    // 只有返回键会钉竖屏：它的语义是「回到原来的竖屏页」。点「退出全屏」
    // 则回到浏览态，设备仍横握时就该留在横屏（横屏浏览 UI），不抢方向。
    await _applySystemUi(pinPortrait: leavingFullScreen && backToPortrait);
    if (mounted) _setState(() {});
  }

  Future<void> _applySystemUi({bool pinPortrait = false}) async {
    _systemUiTouched = true;
    final fullScreen = _fullScreen;
    final operation = _systemUiUpdates.then((_) async {
      if (!mounted || _fullScreen != fullScreen) return;
      if (fullScreen) {
        _portraitPinned = false;
        _portraitPinSuspended = false;
        // Android 15+ ignores Flutter's legacy immersiveSticky under
        // edge-to-edge (target SDK 36); the Android host hides the bars with
        // WindowInsetsController instead (#176).
        if (!_routeCovered) await PlayerSystemUi.hide();
        if (!mounted || !_fullScreen) return;
        // 全屏方向跟片源走：竖版片源铺满竖屏（点「全屏」不该把 9:16 的画面
        // 转成横屏、留一圈黑边），横版片源沿用官方 `ShortSeriesLandActivity`
        // 的 `userLandscape`。尺寸未知（连播切集的新播放器）时不发请求，
        // 免得把正在看的方向翻一下（issue #59）。
        final orientations = _fullScreenOrientationsForSource;
        if (orientations != null) {
          // Listen mode may return a different episode before the reverse
          // transition finishes. Keep the new target without rotating its route.
          if (_routeCovered) {
            _playerOrientation = orientations;
          } else {
            await _setOrientation(orientations);
          }
        }
      } else if (pinPortrait) {
        _portraitPinned = true;
        await _restoreSystemUi();
      } else {
        await _restoreSystemUi();
      }
    });
    _systemUiUpdates = operation.catchError((Object _) {});
    await _systemUiUpdates;
  }

  /// 画面是否处于横屏全屏态。锁只在横屏有效，退出横屏即解锁。
  bool get _isLandscape {
    return _fullScreen && _viewportSize.width > _viewportSize.height;
  }

  /// 窗口本身是否宽大于高（不看是否全屏）。与 `_buildStage` 的 `landscape`
  /// 同源：设备横置就算横屏，不要求用户点过「全屏观看」。
  bool get _windowLandscape => _viewportSize.width > _viewportSize.height;

  /// 「竖屏浏览态」：竖窗口 + 未进全屏 + 未分屏。
  ///
  /// 竖屏目录件（右栏评论、信息层、选集条、全屏观看）与底栏文字操作行都
  /// 只属于这个形态；竖屏全屏是沉浸态，设备没转向也不例外（issue #59 的
  /// 「全屏后按钮还在」）。只能在这里派生一次：各处自己拼 `!landscape &&
  /// !_fullScreen`，漏拼一处就是一层目录 UI 钉在画面上。
  bool get _portraitBrowse =>
      !_splitActive && !_windowLandscape && !_fullScreen;

  bool _isWindowed(Size window) {
    final display = View.of(context).display;
    final pixelRatio = display.devicePixelRatio;
    if (!pixelRatio.isFinite || pixelRatio <= 0) return false;
    return PlayerVideoLayout.isWindowed(
      window: window,
      display: display.size / pixelRatio,
    );
  }

  /// 右缘锁定按钮此刻是否占位（与 [_lockButton] 同门，但不看淡出动画与
  /// 锁定态）：「下一集」卡叠在画面上时要按它让出命中区，否则点卡片会
  /// 点到锁上。
  bool get _landscapeLockShown =>
      widget.shortSeries &&
      widget.landscapeLockEnabled &&
      _isLandscape &&
      !_clearScreen &&
      !_panelOpen &&
      !_overlayOpen &&
      _ready;

  /// 竖屏顶栏行高：返回键与集数那一行。顶栏容器与弹幕层顶部让位共用
  /// 这一份，写两份就会滞。

  /// 横屏顶栏行高：两行标题随系统字号长高时顶栏一起长高。右缘「下一集」卡
  /// 挂在顶栏下沿，必须用同一份高度——写死 56 时，大字号 + 极扁窗口下卡片
  /// 会压进顶栏渐变里。
  double get _landscapeTopBarHeight {
    final scaler = MediaQuery.textScalerOf(context);
    final titleHeight = scaler.scale(15) * 1.2 + 2 + scaler.scale(11.5) * 1.2;
    return math.max(56.0, titleHeight + 8);
  }

  int? get _dramaMode => widget.shortSeries && DramaOrientation.supported
      ? DramaOrientation.current.value.mode
      : null;

  void _onDramaOrientationChanged() {
    if (_dramaMode == null && !_usingDramaOrientation) return;
    _queueSystemUi(() async {
      if (!mounted || _routeCovered) return;
      await _setOrientation(_playerOrientation);
    });
  }

  /// HarmonyOS 直接改主窗口方向：这一版引擎的 SystemChrome 不可靠。
  Future<void> _requestOrientations(List<DeviceOrientation> orientations) =>
      defaultTargetPlatform == TargetPlatform.ohos
      ? _windowOrientation.set(orientations.firstOrNull)
      : SystemChrome.setPreferredOrientations(orientations);

  // 记录播放器原本会请求的方向。换集还没拿到尺寸时沿用它，横版全屏
  // 继续走 SystemChrome。两个通道交接前先还原，避免把横屏存成退出方向。
  Future<void> _setOrientation(List<DeviceOrientation>? request) async {
    final previous = _playerOrientation;
    _playerOrientation = request;
    var mode = mounted && !_routeCovered ? _dramaMode : null;
    if (mode != null &&
        !(request?.contains(DeviceOrientation.landscapeLeft) ?? false)) {
      if (!_usingDramaOrientation && previous != null && previous.isNotEmpty) {
        await _requestOrientations(const []);
        if (!mounted || _routeCovered) return;
        // A switch back to default while clearing the pin has no active
        // native session to close. Restore the player request in this handoff.
        mode = _dramaMode;
        if (mode == null) {
          if (request != null && request.isNotEmpty) {
            await _requestOrientations(request);
          }
          return;
        }
      }
      _usingDramaOrientation = true;
      await _orientationDevice.syncOrientation(mode);
      return;
    }
    if (_usingDramaOrientation) {
      _usingDramaOrientation = false;
      await _orientationDevice.syncOrientation(null);
      if (request == null || request.isEmpty) return;
    }
    if (request != null) {
      await _requestOrientations(request);
    }
  }

  Future<void> _restoreSystemUi({bool releasePin = false}) async {
    if (releasePin) _portraitPinned = false;
    try {
      await _setOrientation(
        _portraitPinned
            ? const [DeviceOrientation.portraitUp]
            : const <DeviceOrientation>[],
      );
      await PlayerSystemUi.show();
    } catch (_) {}
  }

  /// 本页被别的路由盖住 / 回到本页时暂停或恢复竖屏钉。
  ///
  /// `SystemChrome.setPreferredOrientations` 是引擎级的，不随路由释放的话，
  /// 从分屏面板 push 的详情、听剧页会一直被锁在竖屏，直到播放页被 pop。
  void _handleCoverChanged() {
    final animation = _coverAnimation;
    if (animation == null) return;
    final covered = animation.value > 0;
    if (covered == _routeCovered) return;
    _routeCovered = covered;
    _setState(() {});
    if (covered) {
      _endBoost();
      _cancelSeek();
      _cancelLevelGesture(restoreBrightness: true);
      if (_usingDramaOrientation) {
        _queueSystemUi(() => _orientationDevice.syncOrientation(null));
      }
      // 新路由盖住播放页：把系统栏还给上层页面。全屏时不走
      // `_restoreSystemUi`，否则被 push 的详情页会跟着转屏。
      if (_portraitPinned) {
        _portraitPinned = false;
        _portraitPinSuspended = true;
        _queueSystemUi(() => _restoreSystemUi());
      } else if (_fullScreen) {
        _queueSystemUi(() => PlayerSystemUi.show());
      }
      return;
    }
    if (_portraitPinSuspended) {
      _portraitPinSuspended = false;
      _portraitPinned = true;
      _queueSystemUi(() => _restoreSystemUi());
    } else if (_fullScreen) {
      // Restore the latest source and preference only once the route is visible.
      _queueSystemUi(() async {
        if (!mounted || !_fullScreen || _routeCovered) return;
        await PlayerSystemUi.hide();
        if (!mounted || !_fullScreen || _routeCovered) return;
        await _setOrientation(
          _fullScreenOrientationsForSource ?? _playerOrientation,
        );
      });
    } else {
      _onDramaOrientationChanged();
    }
  }

  /// 串行执行系统 UI 变更，后一次不会抢在前一次前面落地。
  void _queueSystemUi(Future<void> Function() operation) {
    final queued = _systemUiUpdates.then((_) => operation());
    _systemUiUpdates = queued.catchError((Object _) {});
  }
}
