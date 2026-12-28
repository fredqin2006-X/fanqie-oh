part of '../video_player_chrome.dart';

extension _VideoPlayerChromePanels on _VideoPlayerChromeState {
  /// 横屏右侧浮层：与选集抽屉同宽同高（右侧约 1/3 屏），200ms 从右滑入。
  ///
  /// 宽屏上的底部弹层会被拉成一条通栏、按钮稀疏排开，视频设置、弹幕设置
  /// 都改成这套右侧面板形态；竖屏仍走官方底部 sheet。几何与安全区规则
  /// 统一在 [PlayerSidePanel] 里——贴右缘铺满、内容自己让开挖孔。
  Future<T?> _showSidePanel<T>({
    required Color background,
    required WidgetBuilder builder,
  }) => PlayerSidePanel.show<T>(
    context: context,
    background: background,
    builder: builder,
  );

  /// 落地一次倍速选择：面板里选档与横屏二级面板共用这一条链路。
  Future<void> _applyRate(double rate) async {
    final generation = ++_rateGeneration;
    _setState(() => _rate = rate);
    try {
      // Persist in selection order. A slow reply to an older native rate
      // change must not save that value after the user's newer selection.
      await Future.wait<void>([
        PlayerPreferences.savePlaybackRate(rate),
        _control((player) => player.setRate(rate)),
      ]);
    } catch (_) {
      if (mounted && generation == _rateGeneration) {
        PlayerToast.show(context, '倍速已生效，但未能保存设置');
      }
    }
  }

  /// 横屏视频设置：右侧面板里的整串设置。
  ///
  /// 一进视频设置、二进弹幕设置/字号，三块面板共用同一条路由
  /// （[PlayletSideSettingsFlow] 内部换层），所以「弹幕设置」「字体大小」按
  /// ✕ 是退回视频设置，而不是一路掉回画面。倍速与清晰度不在这里——底条右
  /// 下角已经显示当前档，点它直接开档位面板。底色与选集抽屉同为 #141414，
  /// 三块右侧浮层并排切换不跳色。
  Future<void> _showSideSettings() async {
    _setState(() => _modalOpen = true);
    try {
      await _showSidePanel<void>(
        background: const Color(0xFF141414),
        builder: (_) => PlayletSideSettingsFlow(
          clearScreen: _clearScreen,
          onToggleClearScreen: _clearScreenPanelAvailable
              ? () => _setClearScreen(!_clearScreen)
              : null,
          danmakuEnabled: widget.danmakuEnabled,
          onToggleDanmaku: widget.onToggleDanmaku,
          danmakuSettings: widget.onDanmakuSettingsChanged == null
              ? null
              : widget.danmakuSettings,
          onDanmakuSettingsChanged: (settings) {
            widget.onDanmakuSettingsChanged!.call(settings);
            unawaited(DanmakuSettings.save(settings));
          },
          onDanmakuReset: () => PlayerToast.show(context, '设置成功'),
          fontScaleLabel: ShortSeriesFontScale.label,
          fontScale: widget.shortSeries,
          showOrientation: widget.shortSeries,
          onFontScaleSelected: () {
            if (mounted) _setState(() {});
          },
          statisticsEnabled: _statisticsVisible,
          onToggleStatistics: () =>
              _setState(() => _statisticsVisible = !_statisticsVisible),
          fillScreen: widget.fillScreen,
          onFillScreenChanged: widget.onFillScreenChanged,
          defaultMute: widget.defaultMute,
          onDefaultMuteChanged: widget.onDefaultMuteChanged,
          onOpenListenMode: widget.onOpenListenMode,
          onOpenOfflineCache: widget.onOpenOfflineCache,
        ),
      );
    } finally {
      if (mounted) _setState(() => _modalOpen = false);
      if (mounted) _scheduleHide();
    }
  }

  /// 横屏底条右下角的倍速：点当前档就开档位面板（官方 jj3.q 同形，
  /// 选中即生效并收起）。
  ///
  /// 视频设置里不再重复放倍速行——底条上已经写着当前档，用户点它要的是
  /// 换档，不是再进一层设置列表。
  Future<void> _showLandscapeRateSheet() async {
    if (_overlayOpen || _panelOpen || _locked) return;
    _endBoost();
    _cancelSeek();
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    _setState(() => _modalOpen = true);
    double? picked;
    try {
      picked = await _showSidePanel<double>(
        background: const Color(0xFF141414),
        builder: (panelContext) => PlayerSidePanelOptionList<double>(
          key: const ValueKey('player-side-rates'),
          title: '倍速',
          panelKey: 'player-side-rates',
          isSelected: (rate) => rate == _rate,
          onBack: () => Navigator.pop(panelContext),
          options: [
            // 档位文案用 chip 形（1x 而不是底条上的「倍速」）：
            // `_rateText` 是给底条显示当前档用的，1 倍时写的是「倍速」。
            for (final rate in PlayerPreferences.playbackRates)
              PlayerSidePanelOption(label: _rateChipLabel(rate), value: rate),
          ],
        ),
      );
    } finally {
      // 先收计账再落地：等原生回执期间不该一直挡着手势。
      if (mounted) _setState(() => _modalOpen = false);
    }
    if (picked != null && mounted) await _applyRate(picked);
    if (mounted) _scheduleHide();
  }

  /// 横屏底条右下角的清晰度：与倍速同形，选中即回传宿主切流。
  Future<void> _showLandscapeQualitySheet() async {
    if (_overlayOpen || _panelOpen || _locked) return;
    _endBoost();
    _cancelSeek();
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    _setState(() => _modalOpen = true);
    try {
      final picked = await _showSidePanel<EpisodeVariant>(
        background: const Color(0xFF141414),
        builder: (panelContext) => PlayerSidePanelOptionList<EpisodeVariant>(
          key: const ValueKey('player-side-quality'),
          title: '清晰度',
          panelKey: 'player-side-quality',
          isSelected: (variant) => variant.url == widget.currentQualityUrl,
          onBack: () => Navigator.pop(panelContext),
          options: [
            for (final variant in widget.qualityVariants)
              PlayerSidePanelOption(label: variant.name, value: variant),
          ],
        ),
      );
      if (picked != null) widget.onQualitySelected?.call(picked);
    } finally {
      if (mounted) _setState(() => _modalOpen = false);
      if (mounted) _scheduleHide();
    }
  }

  /// 视频设置/弹层共用的深色判定：官方风格配置下发深色，或系统处于夜间。
  bool get _panelDarkStyle =>
      PlayerStyleConfig.instance.morePanelDarkStyle ||
      Theme.of(context).brightness == Brightness.dark;

  /// 底栏右下角「倍速」：直接开档位面板（竖屏底部弹层 / 横屏右侧面板）。
  ///
  /// 视频设置里不再放倍速——底栏上已经写着当前档，点它要的是换档，不该再
  /// 绕进设置列表。清晰度同理走 [_showQualityPicker]。
  Future<void> _showRatePicker() async {
    if (_overlayOpen || _panelOpen || _locked) return;
    if (_windowLandscape) {
      await _showLandscapeRateSheet();
      return;
    }
    _endBoost();
    _cancelSeek();
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    _setState(() => _modalOpen = true);
    double? picked;
    try {
      picked = await showPlayletRateSheet(
        context,
        rate: _rate,
        dark: _panelDarkStyle,
      );
    } finally {
      // 先收弹层计账再落地：原生回执慢的时候（`setRate` 未返回）不能把
      // 整页一直算成「有弹层挡着手势」。
      if (mounted) _setState(() => _modalOpen = false);
    }
    if (picked != null && mounted) await _applyRate(picked);
    if (mounted) _scheduleHide();
  }

  /// 底栏右下角「清晰度」：与倍速同形，选中即回传宿主切流。
  Future<void> _showQualityPicker() async {
    if (widget.onQualitySelected == null || widget.qualityVariants.length < 2) {
      return;
    }
    if (_overlayOpen || _panelOpen || _locked) return;
    if (_windowLandscape) {
      await _showLandscapeQualitySheet();
      return;
    }
    _endBoost();
    _cancelSeek();
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    _setState(() => _modalOpen = true);
    try {
      final picked = await showPlayletQualitySheet(
        context,
        variants: widget.qualityVariants,
        currentUrl: widget.currentQualityUrl,
        dark: _panelDarkStyle,
      );
      if (picked != null) widget.onQualitySelected?.call(picked);
    } finally {
      if (mounted) _setState(() => _modalOpen = false);
      if (mounted) _scheduleHide();
    }
  }

  /// 弹幕设置面板（官方 `ay1/v.java`）：竖屏整宽底部 sheet，横屏与选集
  /// 抽屉同宽的右侧面板。滑杆变化实时回调宿主并落盘（官方
  /// UpdateDanmakuConfigEvent）。
  Future<void> _showDanmakuSettings() async {
    final onSettings = widget.onDanmakuSettingsChanged;
    if (onSettings == null) return;
    // 与倍速/清晰度/字号三条弹层同门：面板或弹层在场、锁定时不再叠一层。
    if (_overlayOpen || _panelOpen || _locked) return;
    _endBoost();
    _cancelSeek();
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    _setState(() => _modalOpen = true);
    final landscape = _windowLandscape;
    Widget build(BuildContext _) => PlayletDanmakuSettingsPanel(
      settings: widget.danmakuSettings,
      landscape: landscape,
      onChanged: (settings) {
        onSettings(settings);
        unawaited(DanmakuSettings.save(settings));
      },
      onReset: () => PlayerToast.show(context, '设置成功'),
    );
    try {
      if (landscape) {
        await _showSidePanel<void>(
          background: const Color(0xFF1C1C1C),
          builder: build,
        );
      } else {
        await showModalBottomSheet<void>(
          context: context,
          useSafeArea: true,
          backgroundColor: const Color(0xFF1C1C1C),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
          ),
          builder: build,
        );
      }
    } finally {
      if (mounted) _setState(() => _modalOpen = false);
      // 关闭后重排自动收起：否则控制条会一直留在画面上。
      if (mounted) _scheduleHide();
    }
  }

  /// 字号弹层（官方 `nm3.e`）。弹层本体与 feed 更多面板共用
  /// [showPlayletFontScaleSheet]；这里只管 chrome 侧的时机：守门、
  /// `_modalOpen` 计账与关闭后的隐藏计时。
  /// Note: 字号档作用域/弹幕豁免/弹层不自动关的取舍 — 见
  /// .agents/notes/implemented/feature/2026-09-29-listen-mode-and-font-scale.md
  Future<void> _showFontScaleSheet() async {
    if (_overlayOpen || _panelOpen || _locked) return;
    _setState(() => _modalOpen = true);
    // 选档即时刷新 chrome 树的文字缩放（弹层盖不住整页）。
    await showPlayletFontScaleSheet(
      context,
      onSelected: () {
        if (mounted) _setState(() {});
      },
    );
    if (mounted) _setState(() => _modalOpen = false);
    if (mounted) _scheduleHide();
  }

  /// 「视频设置」面板：只放开关与入口，倍速/清晰度不在这里（底栏右下角
  /// 已经写着当前档，点它走 [_showRatePicker] / [_showQualityPicker]）。
  ///
  /// 更多面板样式分支：官方 `play_control_panel_style_v681.style` 未下发
  /// 或为 0 时是浅色面板（`#FAFAFA`、无取消行），下发 1/2 才是深色 V2
  /// （`Q0()` 染 `#FF1C1C1C`）。
  /// Note: 深/浅两支并存的配置门与死行取舍 — 见
  /// .agents/notes/implemented/feature/2026-09-29-more-panel-light-branch.md
  Future<void> _showSettingsPanel() async {
    if (_overlayOpen || _panelOpen || _locked) return;
    _endBoost();
    _cancelSeek();
    _cancelLevelGesture(restoreBrightness: true);
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    // 横屏走右侧面板里的一整串设置（宫格 → 弹幕设置/字号），与选集抽屉
    // 同宽同高、共用 64dp 标题行。
    if (_windowLandscape) {
      await _showSideSettings();
      return;
    }
    final dark = PlayerStyleConfig.instance.morePanelDarkStyle;
    // 底栏不显示当前档（catalog 形态竖屏）时，面板里留倍速/清晰度入口行。
    // 注意这里的 `!_splitActive` 不能省：getter 在分屏时也为 false（紧凑条
    // 接管了当前档），单靠 `!getter` 会误判成「底栏没有档」，反而在面板里
    // 补出一行，变成两个入口。
    final panelRateEntry = !_bottomRateTextVisible && !_splitActive;
    final panelQualityEntry =
        panelRateEntry &&
        widget.onQualitySelected != null &&
        widget.qualityVariants.length > 1;
    _setState(() => _modalOpen = true);
    var sheetDanmaku = widget.danmakuEnabled;
    var sheetMute = widget.defaultMute;
    var sheetFill = widget.fillScreen;
    // 浅色支也跟随夜间皮肤（官方 SkinDelegate 翻白），否则夜间主题下
    // FAFAFA 底配白字不可见。
    final sheetBackground =
        dark || Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF1C1C1C)
        : const Color(0xFFFAFAFA);
    Widget buildPanel(BuildContext sheetContext) {
      if (widget.shortSeries && !dark) {
        return PlayletMorePanelLight(
          rateLabel: panelRateEntry ? _rateChipLabel(_rate) : null,
          onOpenRate: panelRateEntry ? () => _pendingRatePicker = true : null,
          qualityLabel: panelQualityEntry ? _qualityLabel() : null,
          onOpenQuality: panelQualityEntry
              ? () => _pendingQualityPicker = true
              : null,
          clearScreen: _clearScreen,
          onToggleClearScreen: _clearScreenPanelAvailable
              ? () => _setClearScreen(!_clearScreen)
              : null,
          danmakuEnabled: widget.danmakuEnabled,
          onToggleDanmaku: widget.onToggleDanmaku,
          // 浅色支此前漏了这条：官方两支的「弹幕设置」入口同门（jm3.e），
          // 面板自己会先收起，这里只记一个级联标记。
          onOpenDanmakuSettings: widget.onDanmakuSettingsChanged != null
              ? () => _pendingDanmakuSettings = true
              : null,
          // 官方 `jm3.t0`：行尾当前档 + 点击级联打开字号弹层。
          fontScaleLabel: ShortSeriesFontScale.label,
          onOpenFontSettings: () => _pendingFontScale = true,
          statisticsEnabled: _statisticsVisible,
          onToggleStatistics: () =>
              _setState(() => _statisticsVisible = !_statisticsVisible),
          onOpenListenMode: widget.onOpenListenMode,
          onOpenOfflineCache: widget.onOpenOfflineCache,
        );
      }
      return widget.shortSeries
          ? PlayletMorePanel(
              rateLabel: panelRateEntry ? _rateChipLabel(_rate) : null,
              onOpenRate: panelRateEntry
                  ? () => _pendingRatePicker = true
                  : null,
              qualityLabel: panelQualityEntry ? _qualityLabel() : null,
              onOpenQuality: panelQualityEntry
                  ? () => _pendingQualityPicker = true
                  : null,
              fillScreen: widget.fillScreen,
              onFillScreenChanged: widget.onFillScreenChanged,
              defaultMute: widget.defaultMute,
              onDefaultMuteChanged: widget.onDefaultMuteChanged,
              danmakuEnabled: widget.danmakuEnabled,
              onToggleDanmaku: widget.onToggleDanmaku,
              // 清屏态面板出口：官方清屏后的倍速文字仍打开面板，
              // 面板内「退出清屏」行回画面（jm3.a 的 p0(!zB0)）。
              // 行随 jm3.a 的门（只看 reverse），不随底栏样式——旧底栏
              // 手机分支栏内无入口，这条是官方给的全部出口。
              clearScreen: _clearScreen,
              onToggleClearScreen: _clearScreenPanelAvailable
                  ? () => _setClearScreen(!_clearScreen)
                  : null,
              // 官方 jm3.e：弹幕设置入口在弹幕开关之后。
              onOpenDanmakuSettings: widget.onDanmakuSettingsChanged != null
                  ? () {
                      _pendingDanmakuSettings = true;
                      Navigator.pop(sheetContext);
                    }
                  : null,
              statisticsEnabled: _statisticsVisible,
              onToggleStatistics: () =>
                  _setState(() => _statisticsVisible = !_statisticsVisible),
            )
          : StatefulBuilder(
              builder: (context, setSheetState) => SafeArea(
                top: false,
                // 面板会随大字体变高；矮窗口下必须可滚，否则 RenderFlex 溢出
                // （官方面板本身就是 RecyclerView）。
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 通用播放器没有底栏当前档：留一行倍速入口，档位本身
                      // 不铺开在设置面板里（点开 [_showRatePicker]）。
                      InkWell(
                        key: const ValueKey('player-more-rate-row'),
                        onTap: () {
                          _pendingRatePicker = true;
                          Navigator.pop(sheetContext);
                        },
                        child: SizedBox(
                          height: 44,
                          child: Row(
                            children: [
                              const Text(
                                '倍速',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Color(0xFF1B1B1B),
                                ),
                              ),
                              const Spacer(),
                              // 行尾当前档（面板里不铺开档位，只看得到现在几倍）。
                              Text(
                                _rateChipLabel(_rate),
                                key: const ValueKey('player-more-rate-value'),
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Color(0xFF1B1B1B),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Text(
                                '›',
                                style: TextStyle(
                                  fontSize: 16,
                                  color: Color(0xFF1B1B1B),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // 短剧支的倍速/清晰度不进设置面板：底栏右下角显示当前档，
                      // 点它直接开档位弹层（[_showRatePicker] /
                      // [_showQualityPicker]）。
                      // 官方更多面板第 5 行：弹幕开关（`oi3/k.java:554-568`，
                      // SP `video_danmaku_switch_sp/key_enable_danmaku_by_user`）。
                      // 只有宿主提供了开关回调时才出现。
                      if (widget.onToggleDanmaku != null) ...[
                        const SizedBox(height: 12),
                        Row(
                          key: const ValueKey('player-more-danmaku-row'),
                          children: [
                            const Text(
                              '弹幕',
                              style: TextStyle(
                                fontSize: 14,
                                color: Color(0xFF1B1B1B),
                              ),
                            ),
                            const Spacer(),
                            Switch(
                              key: const ValueKey('player-more-danmaku-switch'),
                              value: sheetDanmaku,
                              onChanged: widget.onToggleDanmaku == null
                                  ? null
                                  : (value) {
                                      widget.onToggleDanmaku!.call();
                                      setSheetState(() => sheetDanmaku = value);
                                    },
                            ),
                          ],
                        ),
                      ],
                      // 官方更多面板：默认静音行（`tm3.b`，只存在内存里）。
                      if (widget.onDefaultMuteChanged != null) ...[
                        const SizedBox(height: 12),
                        _sheetSwitch(
                          'player-more-mute-row',
                          'player-more-mute-switch',
                          '默认静音',
                          sheetMute,
                          onChanged: (value) {
                            widget.onDefaultMuteChanged!.call(value);
                            setSheetState(() => sheetMute = value);
                          },
                        ),
                      ],
                      // 官方更多面板：画面撑满行（SP `is_fill_screen`）。
                      if (widget.onFillScreenChanged != null) ...[
                        const SizedBox(height: 12),
                        _sheetSwitch(
                          'player-more-fill-row',
                          'player-more-fill-switch',
                          '画面撑满',
                          sheetFill,
                          onChanged: (value) {
                            widget.onFillScreenChanged!.call(value);
                            setSheetState(() => sheetFill = value);
                          },
                        ),
                      ],
                      const SizedBox(height: 12),
                      InkWell(
                        key: const ValueKey('player-more-statistics-row'),
                        onTap: () {
                          _setState(
                            () => _statisticsVisible = !_statisticsVisible,
                          );
                          Navigator.pop(sheetContext);
                        },
                        child: SizedBox(
                          height: 44,
                          child: Row(
                            children: [
                              const SizedBox.square(
                                dimension: 24,
                                child: Icon(
                                  Icons.query_stats_rounded,
                                  size: 22,
                                  color: Color(0xFF1B1B1B),
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  '详细统计信息',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Color(0xFF1B1B1B),
                                  ),
                                ),
                              ),
                              Switch(
                                key: const ValueKey(
                                  'player-more-statistics-switch',
                                ),
                                value: _statisticsVisible,
                                onChanged: (value) {
                                  _setState(() => _statisticsVisible = value);
                                  Navigator.pop(sheetContext);
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
    }

    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: widget.shortSeries,
      showDragHandle: !widget.shortSeries,
      constraints: widget.shortSeries
          ? const BoxConstraints(maxWidth: double.infinity)
          : null,
      sheetAnimationStyle: widget.shortSeries
          ? const AnimationStyle(
              duration: Duration(milliseconds: 200),
              reverseDuration: Duration(milliseconds: 200),
            )
          : null,
      barrierColor: widget.shortSeries ? Colors.transparent : null,
      backgroundColor: sheetBackground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          // aae.xml 的 ak1：浅色支 16dp 顶圆角；深色支沿用已核对的 12dp。
          top: Radius.circular(widget.shortSeries ? (dark ? 12 : 16) : 16),
        ),
      ),
      builder: buildPanel,
    );
    if (!mounted) return;
    _setState(() => _modalOpen = false);
    // 更多面板里的「弹幕设置」：等面板收起后再级联打开设置面板，
    // 避免 _modalOpen 的置位被 _showSettingsPanel 的收尾覆盖。
    if (_pendingDanmakuSettings) {
      _pendingDanmakuSettings = false;
      unawaited(_showDanmakuSettings());
      return;
    }
    // 「字体大小」同款级联（官方 `jm3.t0.m()`：面板收起 → 字号弹层）。
    if (_pendingFontScale) {
      _pendingFontScale = false;
      unawaited(_showFontScaleSheet());
      return;
    }
    // 「倍速」行（通用播放器没有底栏当前档）：面板收起后再开档位弹层。
    if (_pendingRatePicker) {
      _pendingRatePicker = false;
      unawaited(_showRatePicker());
      return;
    }
    // 「清晰度」行同款级联。
    if (_pendingQualityPicker) {
      _pendingQualityPicker = false;
      unawaited(_showQualityPicker());
      return;
    }
    if (mounted) _scheduleHide();
  }

  /// 官方更多面板的开关行：整行可点、Switch 自身由行承担点击
  /// （官方的 `SwitchButtonV2` 都调用 `setClickable(false)`）。
  Widget _sheetSwitch(
    String rowKey,
    String switchKey,
    String label,
    bool value, {
    required ValueChanged<bool> onChanged,
  }) => GestureDetector(
    key: ValueKey(rowKey),
    behavior: HitTestBehavior.opaque,
    onTap: () => onChanged(!value),
    child: Row(
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 14, color: Color(0xFF1B1B1B)),
        ),
        const Spacer(),
        Switch(key: ValueKey(switchKey), value: value, onChanged: onChanged),
      ],
    ),
  );

  Future<void> _openRelatedSeries() async {
    await _closePanel();
    if (mounted) widget.onOpenRelatedSeries?.call();
  }

  void _openPanel() {
    // 分屏态选集常驻在下半区/右侧栏，不再弹 sheet。
    if (_splitActive || _locked || _overlayOpen || _panelOpen) return;
    _endBoost();
    _cancelSeek();
    _cancelLevelGesture(restoreBrightness: true);
    _doubleTapGuard?.cancel();
    _hideTimer?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    _setState(() {
      // 抽屉形态看窗口宽高，不看全屏：设备横置时 bottom sheet 在宽屏上
      // 会缩成一条，和「横屏 UI 混乱」同源。
      _panelDrawer =
          widget.shortSeries && _viewportSize.width > _viewportSize.height;
      _panelDrawerClosing = false;
      _panelRestFraction = PlayerVideoLayout.panelFractionFor(_videoSize);
      _panelMaxFraction = _panelRestFraction;
      // Keep this list stable while the panel follows a drag. Replacing it
      // makes DraggableScrollableSheet start a new snap on every rebuild.
      _panelSnapSizes = [_panelRestFraction];
      _panelOpen = true;
      _panelWasVisible = false;
      _panelHeaderDragging = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _panelOpen) unawaited(_animatePanel(_panelRestFraction));
    });
  }

  /// 关面板：抽屉态走 200ms 退场动画后摘除；sheet 态走 extent 动画。
  Future<void> _closePanel() async {
    if (!_panelDrawer) {
      await _animatePanel(0);
      return;
    }
    if (_panelDrawerClosing) return;
    _setState(() => _panelDrawerClosing = true);
    _panelDrawerTimer?.cancel();
    _panelDrawerTimer = Timer(const Duration(milliseconds: 220), () {
      _panelDrawerClosing = false;
      if (mounted) _removePanel();
    });
  }

  void _panelChanged() {
    if (!mounted || !_panel.isAttached) return;
    _panelExtent.value = _panel.size;
    if (_panelFraction > .01) _panelWasVisible = true;
    if (_panelFraction <= .001 && _panelWasVisible && !_panelAnimating) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _panelFraction <= .001 && !_panelAnimating) {
          _removePanel();
        }
      });
    }
  }

  Future<void> _animatePanel(double target) async {
    if (!_panel.isAttached) return;
    final animation = ++_panelAnimation;
    _panelAnimating = true;
    if (target > _panelMaxFraction) {
      _setState(() => _panelMaxFraction = 1);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || animation != _panelAnimation || !_panel.isAttached) {
        return;
      }
    }
    // 跳集与换播放器并发时，sheet 的 scroll position 可能被重建替换，
    // animateTo 的 future 会**永不完成**（真机实测：extent 冻结在 0.64，
    // 面板悬空遮住画面，点遮罩才能恢复）。超时兜底让收起流程必然收敛；
    // 用户拖动打断的场景由下方计数守卫接管，不受超时影响。
    await _panel
        .animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        )
        .timeout(const Duration(milliseconds: 300), onTimeout: () {});
    if (!mounted || animation != _panelAnimation) return;
    _panelAnimating = false;
    if (target == 0) {
      _removePanel();
    } else if (target == _panelRestFraction) {
      _setState(() => _panelMaxFraction = _panelRestFraction);
    }
  }

  bool _onPanelScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // A body drag can cancel the controller's animation future. Invalidate
      // its completion so a later drag-to-close can still remove the panel.
      ++_panelAnimation;
      _panelAnimating = false;
    } else if (notification is ScrollEndNotification) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_panelOpen ||
            _panelAnimating ||
            _panelHeaderDragging) {
          return;
        }
        if ((_panelFraction - _panelRestFraction).abs() < .001 &&
            _panelMaxFraction != _panelRestFraction) {
          _setState(() => _panelMaxFraction = _panelRestFraction);
        }
      });
    }
    return false;
  }

  void _removePanel() {
    FocusManager.instance.primaryFocus?.unfocus();
    _setState(() {
      _panelOpen = false;
      _panelExtent.value = 0;
      _panelWasVisible = false;
      _panelHeaderDragging = false;
      _visible = true;
    });
    _scheduleHide();
  }

  void _startPanelDrag(DragStartDetails details) {
    ++_panelAnimation;
    _panelAnimating = false;
    _panelHeaderDragging = true;
    // Like the reference's drag area, only the header unlocks expansion above
    // the resting height. Scrolling the body keeps the video visible.
    _setState(() => _panelMaxFraction = 1);
  }

  void _dragPanel(DragUpdateDetails details, double height) {
    if (!_panel.isAttached || height <= 0) return;
    ++_panelAnimation;
    _panelAnimating = false;
    _panel.jumpTo((_panel.size - details.delta.dy / height).clamp(0.0, 1.0));
  }

  void _endPanelDrag(DragEndDetails details) {
    if (!_panelHeaderDragging) return;
    _panelHeaderDragging = false;
    final velocity = details.primaryVelocity ?? 0;
    final size = _panelFraction;
    final rest = _panelRestFraction;
    final target = velocity > 600
        ? (size > rest + .1 ? rest : 0.0)
        : velocity < -600
        ? (size < rest - .1 ? rest : 1.0)
        : size < rest / 2
        ? 0.0
        : size < (rest + 1) / 2
        ? rest
        : 1.0;
    unawaited(_animatePanel(target));
  }

  Future<void> _selectEpisode(int index) async {
    IosAudioSession.cancelInterruption(_iosMediaOwner);
    if (index < 0 ||
        index >= widget.episodes.length ||
        index == widget.currentIndex) {
      return;
    }
    _endBoost();
    _cancelSeek(resume: false);
    await widget.onSelectEpisode(index);
    if (mounted) _scheduleHide();
  }

  /// 让 pager 停在 [currentIndex]。
  ///
  /// 分屏与整屏各有一棵 PageView：切换布局时旧树销毁、新树重建，共用的
  /// `PageController` 会让新位置从 `initialPage`（进入播放页时的集数）
  /// 起算，画面于是停在旧集封面上，而音频已经播到当前集。宿主改集数时
  /// 的对账也走这里，两处不再各写一份。
  void _ensurePagerOnCurrent() {
    if (_pagerSyncScheduled) return;
    _pagerSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pagerSyncScheduled = false;
      if (!mounted || !_pages.hasClients || _paging) return;
      final count = widget.episodes.length;
      if (count == 0) return;
      final target = widget.currentIndex.clamp(0, count - 1);
      if ((_pages.page ?? 0).round() != target) {
        _pages.jumpToPage(target);
      }
    });
  }
}
