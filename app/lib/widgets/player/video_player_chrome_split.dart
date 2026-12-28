part of '../video_player_chrome.dart';

/// 分屏手势提示的一行：图标 + 说明。
class _SplitHintLine extends StatelessWidget {
  const _SplitHintLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 14, color: Colors.white70),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          text,
          maxLines: 2,
          style: const TextStyle(fontSize: 11, color: Colors.white),
        ),
      ),
    ],
  );
}

extension _VideoPlayerChromeSplit on _VideoPlayerChromeState {
  /// 分屏手势提示只在每次进播放页后的第一次进分屏出现一次。
  void _showSplitHintIfNeeded() {
    if (_splitHintShown) return;
    _splitHintShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_splitActive) return;
      _setState(() => _splitHintVisible = true);
      _splitHintTimer?.cancel();
      _splitHintTimer = Timer(const Duration(milliseconds: 3500), () {
        if (mounted) _setState(() => _splitHintVisible = false);
      });
    });
  }

  Widget _splitHintOverlay() {
    // 横屏分屏的下半区在右侧：提示文案跟着布局走，不写死「下方」。
    final sideBySide = _viewportSize.width > _viewportSize.height;
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: const Alignment(0, .62),
          child: AnimatedOpacity(
            key: const ValueKey('player-split-hint'),
            opacity: _splitHintVisible ? 1 : 0,
            duration: const Duration(milliseconds: 240),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xB3000000),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _SplitHintLine(
                    icon: Icons.swap_vert_rounded,
                    text: '左半屏上下滑调亮度 · 右半屏上下滑调音量',
                  ),
                  const SizedBox(height: 4),
                  // 面板 Tab 叫「简介 / 评论」，提示沿用同一套称呼。
                  _SplitHintLine(
                    icon: Icons.swipe_rounded,
                    text: sideBySide
                        ? '右侧栏左右滑切换简介 / 评论 · 点分隔条收起'
                        : '下方左右滑切换简介 / 评论 · 拖分隔条调比例',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 是否把画面收进分屏视频盒。
  ///
  /// 只有宿主传了 [VideoPlayerChrome.splitPanel]（短剧播放页）才可能分屏；
  /// 全屏态永远回到整屏——官方「全屏观看」是独立的横屏 Activity，没有下半区。
  /// Auto uses available pane space, not device identity. Narrow portrait
  /// windows retain the existing stacked layout for wide sources.
  bool _shouldUseSplit(Size window, EdgeInsets insets) {
    if (_pictureInPicture ||
        widget.splitPanel == null ||
        !widget.shortSeries ||
        _fullScreen) {
      return false;
    }
    if (_sourceKnown) {
      _lastSourceWide = _videoSize.width > _videoSize.height;
    } else if (widget.currentEpisodeVertical case final vertical?) {
      _lastSourceWide = !vertical;
    }
    switch (widget.layoutMode) {
      case PlayerLayoutMode.immersive:
        return false;
      case PlayerLayoutMode.split:
        return true;
      case PlayerLayoutMode.auto:
        if (window.width >= window.height) {
          return PlayerVideoLayout.canAutoSplitSideways(
            window: window,
            insets: insets,
          );
        }
        // 尺寸未知沿用上次判定：按固定方向猜会让竖版剧每集先闪一次分屏。
        return _lastSourceWide ?? false;
    }
  }

  /// 分屏开关只改布局、不动播放器；但切换进分屏时必须摘掉可能开着的
  /// sheet/drawer，否则 PopScope 会一直拦返回键，而面板已经不再渲染。
  void _syncSplitState(bool split) {
    final wasSplit = _splitActive;
    _splitActive = split;
    if (split && !wasSplit) {
      // 分屏没有「竖屏底栏常驻」形态：控件照常 3 秒收起。
      // 起手档位先读一次并缓存，第一下滑动就能从当前亮度/音量接着走。
      if (!_harmonyLevels) unawaited(_readGestureLevels());
      _showSplitHintIfNeeded();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _splitActive) _scheduleHide();
      });
    } else if (!split && wasSplit) {
      // 退出分屏：手势 HUD 与手势提示都不该留在整屏形态上；亮度覆盖保留
      // 到页面退出。
      _splitHintTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _splitActive) return;
        _cancelLevelGesture(restoreBrightness: true);
        if (_splitHintVisible) _setState(() => _splitHintVisible = false);
      });
    }
    if (!split || !_panelOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_splitActive || !_panelOpen) return;
      ++_panelAnimation;
      _panelAnimating = false;
      _panelDrawerTimer?.cancel();
      _panelDrawerClosing = false;
      _setState(() {
        _panelOpen = false;
        _panelDrawer = false;
        _panelExtent.value = 0;
        _panelWasVisible = false;
        _panelHeaderDragging = false;
      });
    });
  }

  Widget _retainedSplitPanel(
    BuildContext context, {
    required bool sideBySide,
    required bool hidden,
    required TextScaler outerScaler,
  }) => Offstage(
    offstage: hidden,
    child: ExcludeFocus(
      excluding: hidden,
      child: TickerMode(
        enabled: !hidden,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: outerScaler),
          child: KeyedSubtree(
            key: _splitPanelKey,
            child: SplitPanelAxis(
              sideBySide: sideBySide,
              child: widget.splitPanel!,
            ),
          ),
        ),
      ),
    ),
  );

  /// 分屏：竖屏上下（视频盒 + 下半区），横屏左右（左视频 + 右侧栏）。
  ///
  /// 外层 SafeArea 一次性吃掉状态栏/导航栏/刘海，视频盒与面板都不再各自
  /// 叠加 inset；背景取主题 canvas，与面板同色，圆角切口不露出黑色。
  Widget _buildSplit(
    BuildContext context, {
    required Size window,
    required EdgeInsets insets,
    required TextScaler outerScaler,
  }) {
    final palette = HomePalette.of(context);
    final sideBySide = window.width > window.height;
    final roomySideBySide = PlayerVideoLayout.canAutoSplitSideways(
      window: window,
      insets: insets,
    );
    final availableWidth = math.max(0.0, window.width - insets.horizontal);
    final availableHeight = math.max(
      0.0,
      window.height - insets.top - insets.bottom,
    );
    // 分隔条厚度：竖屏占高度、横屏占宽度。ratio 把分隔条也算在视频区里，
    // 拖动时只和整段可用长度相除，不会因为分隔条厚度反复漂移。
    const dividerExtent = PlayerVideoLayout.splitDividerExtent;
    final defaultRatio = sideBySide
        ? (PlayerVideoLayout.splitLeftWidth(window: window, insets: insets) +
                  dividerExtent) /
              math.max(availableWidth, 1)
        : (PlayerVideoLayout.splitTopHeight(
                    window: window,
                    insets: insets,
                    videoSize: _videoSize,
                  ) +
                  dividerExtent) /
              math.max(availableHeight, 1);
    final panel = widget.splitPanel;
    if (panel == null) return const SizedBox.shrink();
    // 面板的「上下 / 左右」形制由这里决定：它只是窗口里裁出的一条窄边，
    // 拿它自己的宽高比反推会判反（横屏右侧栏 324×420，比高还窄）。
    // 分隔条不随比例重建：拖拽长度只跟可用尺寸有关。
    final divider = _splitDivider(
      vertical: !sideBySide,
      extent: sideBySide ? availableWidth : availableHeight,
      fallback: defaultRatio,
      palette: palette,
    );
    return ColoredBox(
      color: palette.canvas,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          // 顶部那条已铺成深色（见下方 [splitStatusBarColor]），图标
          // 必须转白；墨水屏仍走白底黑图标。
          statusBarIconBrightness: palette.eink
              ? Brightness.dark
              : Brightness.light,
          statusBarBrightness: palette.eink
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarColor: palette.canvas,
          systemNavigationBarIconBrightness: palette.dark
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarDividerColor: palette.canvas,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 只铺状态栏这一条：面板仍是浅色画布，只有压在黑视频上
            // 的那条要跟视频同色（判据见 [splitStatusBarColor]）。
            if (insets.top > 0)
              Positioned(
                key: const ValueKey('player-split-status-bar'),
                left: 0,
                right: 0,
                top: 0,
                height: insets.top,
                child: ColoredBox(color: splitStatusBarColor(palette)),
              ),
            SafeArea(
              child: MediaQuery(
                // 面板是普通页面文字：还原外层字号档，不跟短剧 UI 一起放大。
                data: MediaQuery.of(context).copyWith(textScaler: outerScaler),
                // Dragging only relayouts the split; the keyed panel keeps its
                // tab, scroll controllers and in-flight requests.
                child: ValueListenableBuilder<double?>(
                  valueListenable: _splitRatio,
                  builder: (context, dragged, _) {
                    // 换轴后旧比例作废：竖屏 0.28 当成横屏宽度比例会把画面
                    // 缩成一条，回落到该轴自己的默认值。
                    final draggedRatio = _splitRatioSideBySide == sideBySide
                        ? dragged
                        : null;
                    final ratio = roomySideBySide
                        ? PlayerVideoLayout.clampSideSplitRatio(
                            draggedRatio ?? defaultRatio,
                            availableWidth,
                          )
                        : (draggedRatio ?? defaultRatio).clamp(.25, .85);
                    final openVideoWidth = sideBySide
                        ? math.max(0.0, availableWidth * ratio - dividerExtent)
                        : availableWidth;
                    final openVideoHeight = sideBySide
                        ? availableHeight
                        : math.min(
                            math.max(0.0, availableHeight - dividerExtent),
                            math.max(
                              96.0,
                              availableHeight * ratio - dividerExtent,
                            ),
                          );
                    final panelWidth = sideBySide
                        ? math.max(
                            0.0,
                            availableWidth - openVideoWidth - dividerExtent,
                          )
                        : availableWidth;
                    final panelHeight = sideBySide
                        ? availableHeight
                        : math.max(
                            0.0,
                            availableHeight - openVideoHeight - dividerExtent,
                          );
                    _splitPanelSize = Size(panelWidth, panelHeight);
                    _splitPanelSideBySide = sideBySide;
                    final videoWidth = _splitCollapsed
                        ? availableWidth
                        : openVideoWidth;
                    final videoHeight = _splitCollapsed
                        ? availableHeight
                        : openVideoHeight;
                    // 视频盒单独成层：弹幕 / 控件动画只重绘上半区，不带着
                    // 下半区选集列表一起重绘。
                    final stage = RepaintBoundary(
                      child: SizedBox(
                        key: const ValueKey('player-split-stage'),
                        width: videoWidth,
                        height: videoHeight,
                        child: _buildStage(
                          context,
                          window: Size(videoWidth, videoHeight),
                          insets: EdgeInsets.zero,
                          compact: true,
                          outerScaler: outerScaler,
                        ),
                      ),
                    );
                    // 折叠后视频盒占满可用区域，右下角留一个「选集」按钮恢复
                    // 面板；竖屏抬高一点避开底部紧凑控制条。
                    final stageLayer = Stack(
                      children: [
                        stage,
                        if (_splitCollapsed)
                          Positioned(
                            right: 12,
                            bottom: sideBySide ? 12 : 64,
                            child: _splitExpandButton(),
                          ),
                      ],
                    );
                    // Stable children retain the detail tab and scroll position
                    // across collapse and axis changes, without zero-size layout.
                    return Stack(
                      children: [
                        Positioned(left: 0, top: 0, child: stageLayer),
                        if (!_splitCollapsed)
                          Positioned(
                            left: sideBySide ? openVideoWidth : 0,
                            top: sideBySide ? 0 : openVideoHeight,
                            width: sideBySide ? dividerExtent : availableWidth,
                            height: sideBySide
                                ? availableHeight
                                : dividerExtent,
                            child: divider,
                          ),
                        Positioned(
                          key: const ValueKey('player-split-panel-slot'),
                          right: 0,
                          bottom: 0,
                          width: panelWidth,
                          height: panelHeight,
                          child: _retainedSplitPanel(
                            context,
                            sideBySide: sideBySide,
                            hidden: _splitCollapsed,
                            outerScaler: outerScaler,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 拖动分隔条：delta 是本次拖拽位移，extent 是该轴可用长度。
  void _dragSplit(
    double delta,
    double extent,
    double fallback, {
    required bool sideBySide,
  }) {
    if (extent <= 0) return;
    // 换轴后旧比例作废，从该轴自己的默认值起算。
    final current =
        (_splitRatioSideBySide == sideBySide ? _splitRatio.value : null) ??
        fallback;
    final roomySideBySide =
        sideBySide &&
        PlayerVideoLayout.canAutoSplitSideways(
          window: _viewportSize,
          insets: MediaQuery.paddingOf(context),
        );
    final next = roomySideBySide
        ? PlayerVideoLayout.clampSideSplitRatio(
            current + delta / extent,
            extent,
          )
        : (current + delta / extent).clamp(.25, .85);
    if ((next - current).abs() < .001) return;
    _splitRatioSideBySide = sideBySide;
    _splitRatio.value = next;
  }

  /// 分屏分隔条：竖屏上下拖改视频盒高度，横屏左右拖改视频宽度；点一下
  /// 收起整个下半区/右侧栏，把画面留成整屏。
  Widget _splitDivider({
    required bool vertical,
    required double extent,
    required double fallback,
    required HomePalette palette,
  }) {
    final handle = Container(
      width: vertical ? 42 : 4,
      height: vertical ? 4 : 42,
      decoration: BoxDecoration(
        color: palette.muted.withValues(alpha: .6),
        borderRadius: BorderRadius.circular(2),
      ),
    );
    return GestureDetector(
      key: const ValueKey('player-split-divider'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _setState(() => _splitCollapsed = true),
      onVerticalDragUpdate: vertical
          ? (details) => _dragSplit(
              details.delta.dy,
              extent,
              fallback,
              sideBySide: !vertical,
            )
          : null,
      onHorizontalDragUpdate: vertical
          ? null
          : (details) => _dragSplit(
              details.delta.dx,
              extent,
              fallback,
              sideBySide: !vertical,
            ),
      child: Semantics(
        label: vertical ? '上下拖动调整分屏比例，点击收起' : '左右拖动调整分屏比例，点击收起',
        child: MouseRegion(
          cursor: vertical
              ? SystemMouseCursors.resizeRow
              : SystemMouseCursors.resizeColumn,
          child: SizedBox(
            height: vertical
                ? PlayerVideoLayout.splitDividerExtent
                : double.infinity,
            width: vertical
                ? double.infinity
                : PlayerVideoLayout.splitDividerExtent,
            child: Center(child: handle),
          ),
        ),
      ),
    );
  }

  /// 折叠状态下的恢复入口：视频盒右下角的「选集」小胶囊。
  Widget _splitExpandButton() => Material(
    color: const Color(0x99000000),
    shape: const StadiumBorder(),
    child: InkWell(
      key: const ValueKey('player-split-expand'),
      customBorder: const StadiumBorder(),
      onTap: () => _setState(() => _splitCollapsed = false),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.unfold_more_rounded, size: 15, color: Colors.white),
            SizedBox(width: 4),
            Text('选集', style: TextStyle(fontSize: 11, color: Colors.white)),
          ],
        ),
      ),
    ),
  );

  /// 分屏视频盒的上下滑档位 HUD：图标 + 「亮度/音量」+ 百分比 + 细进度条。
  /// 只做反馈，真正的档位由原生窗口/音频通道生效。原生读不到档位时改成
  /// 「暂不可用」，避免用户以为手势没生效。
  Widget _gestureHudOverlay(_GestureHudState state) {
    final brightness = state.kind == _GestureKind.brightness;
    final unavailable = state.unavailable;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.center,
        child: Container(
          key: const ValueKey('player-gesture-hud'),
          width: math.min(
            _stageWidth - 24,
            math.max(168, 100 + MediaQuery.textScalerOf(context).scale(90)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xCC000000),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    unavailable
                        ? Icons.error_outline_rounded
                        : brightness
                        ? Icons.brightness_6_rounded
                        : Icons.volume_up_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      unavailable
                          ? (brightness ? '亮度不可用' : '音量不可用')
                          : (brightness ? '亮度' : '音量'),
                      key: ValueKey(
                        unavailable
                            ? 'player-gesture-unavailable'
                            : 'player-gesture-label',
                      ),
                      style: const TextStyle(fontSize: 12, color: Colors.white),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    unavailable ? '--' : '${(state.value * 100).round()}%',
                    key: const ValueKey('player-gesture-percent'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: unavailable ? 0 : state.value,
                  minHeight: 3,
                  backgroundColor: const Color(0x4DFFFFFF),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    unavailable
                        ? const Color(0x66FFFFFF)
                        : const Color(0xFFFA6725),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 分屏视频盒的紧凑控制条：第一行「时间 + 进度 + 总时长」，第二行
  /// 「播放/暂停、下一集、倍速、全屏」。显隐跟随控件（3 秒自动收起）。
  Widget _compactBar() => Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    child: IgnorePointer(
      ignoring: _seeking,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 4),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Color(0xB3000000)],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListenableBuilder(
              listenable: _timeline,
              builder: (context, _) {
                final duration = widget.duration;
                final shown =
                    _seekValue.value != null && duration > Duration.zero
                    ? Duration(
                        milliseconds:
                            (_seekValue.value! * duration.inMilliseconds)
                                .round(),
                      )
                    : _position.value;
                return Row(
                  children: [
                    Text(
                      _hms(shown),
                      key: const ValueKey('compact-time'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        shadows: [_landShadow],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: StorySeekBar(
                        key: const ValueKey('compact-seek'),
                        value: _progressValue,
                        enabled: duration > Duration.zero,
                        seeking: _seeking,
                        onStart: _startSeek,
                        onChanged: (value) => _seekValue.value = value,
                        onEnd: (value) => unawaited(_finishSeek(value)),
                        onCancel: _cancelSeek,
                        trackWidth: 2,
                        thumbRadius: 6,
                        progressColor: const Color(0xFFFA6725),
                        trackColor: const Color(0x4DFFFFFF),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _hms(duration),
                      key: const ValueKey('compact-total-time'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        shadows: [_landShadow],
                      ),
                    ),
                  ],
                );
              },
            ),
            SizedBox(
              height: 32,
              child: Row(
                children: [
                  _landIconButton(
                    'compact-play',
                    _playbackRequested
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    _playbackRequested ? '暂停' : '播放',
                    _togglePlayback,
                  ),
                  if (widget.episodes.length > 1)
                    _landIconButton(
                      'compact-next',
                      Icons.skip_next_rounded,
                      '下一集',
                      _nextEpisodeOrToast,
                    ),
                  const Spacer(),
                  _landText(
                    'compact-rate',
                    _rateText(_rate),
                    _showRatePicker,
                    minSize: 32,
                  ),
                  const SizedBox(width: 16),
                  _landIconButton(
                    'compact-fullscreen',
                    Icons.fullscreen_rounded,
                    '全屏',
                    _toggleFullScreen,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
