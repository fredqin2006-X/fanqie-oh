part of '../video_player_chrome.dart';

/// 官方横屏文字/图标阴影（c0i/c0h：@color/da=#33000000，dx/dy 1、半径 1）。
const _landShadow = Shadow(
  color: Color(0x33000000),
  offset: Offset(1, 1),
  blurRadius: 1,
);

extension _VideoPlayerChromeBars on _VideoPlayerChromeState {
  Widget _positionVideo({
    required Size window,
    required EdgeInsets insets,
    required Widget child,
    bool fitVideo = false,
    bool compact = false,
  }) => ValueListenableBuilder<double>(
    valueListenable: _panelExtent,
    child: child,
    builder: (context, fraction, child) {
      final layout = PlayerVideoLayout.calculate(
        window: window,
        insets: insets,
        videoSize: _videoSize,
        // 横屏窗口与主动全屏使用同一画面规则；横置进入时也不能沿用
        // 竖屏的裁切和信息区留白。这里只改变几何，不改变返回/转屏状态。
        // 分屏视频盒同理：盒子里只求完整显示，撑满会裁掉字幕。
        fit: compact
            ? VideoFit.contain
            : PlayerVideoLayout.fitFor(
                fillScreen: widget.fillScreen,
                fullScreen: _fullScreen || _windowLandscape,
                windowed: _isWindowed(window),
              ),
        panelFraction: compact ? 0 : fraction,
        restingPanelFraction: compact ? 0 : _panelRestFraction,
        fullScreen: _fullScreen || _windowLandscape,
        compact: compact,
      );
      // Retain the video/cover subtree while only its rectangle follows the
      // panel. DraggableScrollableSheet already retains its own content.
      return Positioned.fromRect(
        rect: fitVideo ? layout.video : layout.viewport,
        child: child!,
      );
    },
  );

  /// 顶栏。竖屏只有「第N集」一行；横屏按 B站 排成两行——剧名｜集数 +
  /// 「全N集 · 状态」，右侧是小窗（宿主启用时）与更多（⋮ 打开右侧面板）。横屏评论入口已按
  /// 用户要求移除（竖屏右栏的评论按钮保留）；选集入口在底条，弹幕开关与
  /// 设置都在更多面板里。
  Widget _topBar(EdgeInsets insets, {required bool landscape}) {
    // 两行标题在系统大字号下会超过 56dp：按当前字号先量一遍，宁可把顶栏
    // 连同渐变一起长高，也不让 Column 溢出。高度与右缘元素同源。
    final rowHeight = landscape
        ? _landscapeTopBarHeight
        : _portraitTopBarHeight;
    return Positioned(
      // 渐变底色铺满整宽（只让控件本身避开挖孔），否则横握带摄像头的
      // 一侧会出现一条没有压暗的亮缝，跟底条的通栏渐变成两截。
      left: 0,
      right: 0,
      top: 0,
      child: Container(
        // 顶栏实际占位（含随字号长高的行高）：右缘「下一集」卡等元素要按
        // 它让位，测试也靠这个 key 量真实高度。
        key: const ValueKey('player-top-bar'),
        height: insets.top + rowHeight,
        padding: EdgeInsets.only(
          top: insets.top,
          left: insets.left,
          right: insets.right,
        ),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            // 两行标题需要更实的底色才压得住画面；竖屏全屏同理——弹幕会
            // 铺到顶栏那块，原有的浅压暗看不清标题。
            stops: landscape || _fullScreen ? const [0, .55, 1] : null,
            colors: landscape || _fullScreen
                ? const [
                    Color(0xB3000000),
                    Color(0x80000000),
                    Color(0x00000000),
                  ]
                : const [Colors.black54, Colors.transparent],
          ),
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: '返回',
              onPressed: _back,
              icon: const Icon(
                Icons.arrow_back_ios_new,
                color: Colors.white,
                size: 22,
              ),
            ),
            Expanded(
              child: landscape
                  ? _landscapeTitle()
                  : Text(
                      // 官方播放页顶栏标题就是「第1集」这样的集数（截图），
                      // 剧名在底部信息层。
                      _episodeNumberLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
            ),
            if (isMediaDesktop)
              ValueListenableBuilder<double>(
                valueListenable: _desktopVolume,
                builder: (_, value, _) => DesktopVolumeControl(
                  color: Colors.white,
                  value: value,
                  unmute: PlayerPanelPreferences.takeUnmuteLevel,
                  onChanged: _changeDesktopVolume,
                  onOpenChanged: (open) {
                    if (!mounted) return;
                    _desktopVolumeOpen = open;
                    if (open) {
                      _hideTimer?.cancel();
                    } else {
                      _scheduleHide();
                    }
                  },
                ),
              ),
            if (widget.showPictureInPictureButton) ...[
              IconButton(
                key: const ValueKey('player-pip-button'),
                tooltip: '小窗',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                visualDensity: VisualDensity.standard,
                onPressed: widget.onEnterPictureInPicture,
                icon: const Icon(
                  Icons.picture_in_picture_alt_rounded,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 8),
            ],
            IconButton(
              key: const ValueKey('player-more-button'),
              tooltip: '更多',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              visualDensity: VisualDensity.standard,
              onPressed: _showSettingsPanel,
              icon: const Icon(Icons.more_vert, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  /// 横屏顶栏的两行标题：剧名与集数同行（剧名加粗），第二行给集数与
  /// 连载状态——都是已有数据，不新拉接口。
  Widget _landscapeTitle() {
    final total = widget.episodes.length;
    final status = widget.seriesStatus;
    final meta = [
      if (_completeCatalogue && total > 1) '全$total集',
      if (status != null && status.isNotEmpty) status,
    ].join(' · ');
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$_seriesTitle｜$_episodeNumberLabel',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0x99FFFFFF),
              fontSize: 11.5,
              height: 1.2,
            ),
          ),
        ],
      ],
    );
  }

  /// 追剧、点赞、分享移除后，右侧只保留已接入的评论入口。
  Widget _rightBar(EdgeInsets insets) {
    if (widget.onComments == null) return const SizedBox.shrink();
    return Positioned(
      right: insets.right + 12,
      bottom: insets.bottom + 172,
      child: _commentButton(),
    );
  }

  Widget _commentButton() => Semantics(
    button: true,
    label: '评论',
    child: GestureDetector(
      key: const ValueKey('player-comment-button'),
      onTap: widget.onComments,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/images/drama/rail_comment.webp',
              width: 46,
              height: 46,
              fit: BoxFit.contain,
            ),
            const SizedBox(height: 2),
            Text(
              PlayletCommentPage.entryLabel(widget.commentCount),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                height: 1.1,
                fontWeight: FontWeight.bold,
                color: Color(0xCCFFFFFF),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// 按视频下沿放全屏/评论，并用实际信息区高度让位，避免长字和原著卡
  /// 挤住按钮。空白区域不参与命中测试，仍交给画面手势。
  Widget _portraitControls({
    required EdgeInsets insets,
    required double videoBottom,
    required bool controls,
    required bool hotBar,
  }) => Positioned.fill(
    child: CustomMultiChildLayout(
      delegate: _PortraitControlsLayout(
        insets: insets,
        videoBottom: videoBottom,
      ),
      children: [
        LayoutId(
          id: _PortraitSlot.information,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _information(showPill: false, showBook: false),
              if (hotBar)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: PlayletHotCommentBar(
                    comments: widget.hotComments,
                    onTap: widget.onHotCommentTap,
                    active: _appActive && !_overlayOpen && !_panelOpen,
                  ),
                ),
              if (widget.originalBook != null)
                _originalBookCard(widget.originalBook!, edgeToEdge: true)
              else
                // 无原著条承接进度线时，热评触区必须留在进度触区之上。
                const SizedBox(height: 24),
            ],
          ),
        ),
        if (controls && !_hideFullscreenPill)
          LayoutId(id: _PortraitSlot.fullscreen, child: _fullscreenPill()),
        if (controls && widget.onComments != null)
          LayoutId(id: _PortraitSlot.comments, child: _commentButton()),
      ],
    ),
  );

  /// 新底栏文字样式来自 `SingleVideoHolder.q8()`；48dp 点击区是本地取舍。
  /// 操作行独立于标题高度，窄屏大字可换行（源码对照文档 §32）。
  Widget _screenTexts() => widget.newPlayerBottomStyle || widget.hasBanner
      ? Wrap(
          alignment: WrapAlignment.end,
          spacing: 0,
          runSpacing: 4,
          children: [
            _screenTextButton(
              'player-rate-text',
              _rateText(_rate),
              _showRatePicker,
            ),
            if (_clearScreenAvailable)
              _screenTextButton(
                'player-clear-screen',
                _clearScreen ? '恢复' : '清屏',
                () => _setClearScreen(!_clearScreen),
              ),
            // 清屏态压掉了顶栏 ⋮，「倍速」文字又只管换档：底栏补一个
            // 「设置」出口，视频设置（弹幕设置/字号/退出清屏）不至于点不到。
            if (_clearScreen)
              _screenTextButton(
                'player-settings-text',
                '设置',
                _showSettingsPanel,
              ),
          ],
        )
      : _legacyBottomActions();

  /// bom.xml：手机旧栏无清屏；pad 分支是 28dp 图标 + 2dp 间距 + 文案。
  /// 官方项序「清晰度 → 倍速」（`bom.xml`：`@drawable/b2s`+`@string/dqa`
  /// 在 `b2t`+`eby` 之前），清晰度仅多档流在场时出现（与面板同门，
  /// `oi3/k.P()`），单流不冒充官方恒显的分辨率名。
  Widget _legacyBottomActions() => Padding(
    padding: const EdgeInsets.only(right: 12),
    child: Wrap(
      key: const ValueKey('player-legacy-actions'),
      alignment: WrapAlignment.end,
      spacing: 16,
      children: [
        if (widget.qualityVariants.length > 1)
          _legacyAction(
            'player-quality-text',
            _qualityLabel(),
            const SizedBox(
              width: 28,
              height: 28,
              child: CustomPaint(painter: QualityIconPainter()),
            ),
            _showQualityPicker,
          ),
        _legacyAction(
          'player-rate-text',
          _rateText(_rate),
          const SizedBox(
            width: 28,
            height: 28,
            child: CustomPaint(painter: _LegacyRatePainter()),
          ),
          _showRatePicker,
        ),
        if (_clearScreenAvailable)
          _legacyAction(
            'player-clear-screen',
            _clearScreen ? '还原' : '清屏',
            _clearScreen
                ? Image.asset(
                    'assets/images/drama/legacy_restore.webp',
                    width: 20,
                    height: 20,
                  )
                : const PlayletClearScreenIcon(),
            () => _setClearScreen(!_clearScreen),
          ),
        // 清屏态压掉了顶栏 ⋮：旧底栏同样补一个「设置」出口（与新栏同形）。
        if (_clearScreen)
          _legacyAction(
            'player-settings-text',
            '设置',
            const Icon(Icons.more_vert, size: 20, color: Colors.white),
            _showSettingsPanel,
          ),
      ],
    ),
  );

  Widget _legacyAction(
    String key,
    String label,
    Widget icon,
    VoidCallback onTap,
  ) => Semantics(
    button: true,
    child: GestureDetector(
      key: ValueKey(key),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 2),
            Text(
              label,
              style: const TextStyle(fontSize: 14, color: Colors.white),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _screenTextButton(String key, String label, VoidCallback onTap) =>
      Semantics(
        button: true,
        child: GestureDetector(
          key: ValueKey(key),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  /// 胶囊本体见 [PlayletFullscreenPill]：竖屏目录态、竖屏全屏的贴底出口
  /// 与通用播放器共用同一份文案与内边距。
  Widget _fullscreenPill() => PlayletFullscreenPill(
    fullScreen: _fullScreen,
    shortSeries: widget.shortSeries,
    onTap: _toggleFullScreen,
  );

  /// 新栏由 `_portraitControls` 分开定位全屏按钮与信息区；旧栏和通用
  /// 播放器保留列布局。原著数据来自 `/related`，无数据不填占位卡片。
  Widget _information({required bool showPill, required bool showBook}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black54],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showPill && !_hideFullscreenPill)
            Center(child: _fullscreenPill()),
          if (showPill && !_hideFullscreenPill) const SizedBox(height: 12),
          // 官方标题行整行可点（ql3/v0 `a1()`，埋点 enter_from="title"），
          // 落点是剧集详情页。
          GestureDetector(
            key: const ValueKey('player-series-title'),
            onTap: widget.onOpenSeriesDetail,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _seriesTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: widget.shortSeries ? 16 : 20,
                      fontWeight: FontWeight.bold,
                      shadows: const [
                        Shadow(color: Colors.black45, blurRadius: 8),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 8,
                  height: 16,
                  child: Image.asset(
                    'assets/images/drama/info_arrow.webp',
                    fit: BoxFit.contain,
                  ),
                ),
              ],
            ),
          ),
          if (widget.aiGenerated) ...[
            const SizedBox(height: 8),
            Row(
              children: const [
                Icon(Icons.info_outline, size: 13, color: Color(0x99FFFFFF)),
                SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '作者声明：内容由AI生成',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: Color(0x99FFFFFF)),
                  ),
                ),
              ],
            ),
          ],
          if (showBook && widget.originalBook != null)
            _originalBookCard(widget.originalBook!),
        ],
      ),
    );
  }

  /// 原著书卡（官方截图第二十二轮）：深色圆角条，白色小方徽 + 深色书本
  /// 图标 + 「原著《书名》」14sp bold 白 + 8×16dp 右箭头（`info_arrow`），
  /// 点击进原著详情页（`/related` kind=book，audio 页同一条跳转链路）。
  Widget _originalBookCard(RelatedWork book, {bool edgeToEdge = false}) =>
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: GestureDetector(
          key: const ValueKey('player-original-book'),
          onTap: widget.onOpenOriginalBook,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 44,
            padding: EdgeInsets.symmetric(horizontal: edgeToEdge ? 16 : 12),
            decoration: BoxDecoration(
              color: edgeToEdge
                  ? const Color(0xFF1C1C1C)
                  : const Color(0x14FFFFFF),
              borderRadius: edgeToEdge
                  ? const BorderRadius.vertical(bottom: Radius.circular(12))
                  : BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.all(Radius.circular(5)),
                  ),
                  child: const Icon(
                    Icons.menu_book_rounded,
                    size: 13,
                    color: Color(0xFF1B1B1B),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '原著《${book.title}》',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 8,
                  height: 16,
                  child: Image.asset(
                    'assets/images/drama/info_arrow.webp',
                    fit: BoxFit.contain,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  /// 官方选集底栏（截图第二十二轮）：圆角深灰条「选集 · 已完结 · 全82集」
  /// + 上箭头，点击弹选集面板（`key_launch_catalog_panel` 弹的就是它）。
  /// 状态段用 `@string/ag_`（已完结）/`agb`（连载中），由宿主从
  /// `book_detail.creation_status` 取好传入；无数据只显示「选集 · 全N集」
  /// （官方文案 `@string/e6r`「全%s集」）。
  Widget _catalogBar(EdgeInsets insets, {bool compact = false}) {
    final catalog = GestureDetector(
      key: const ValueKey('player-catalog-bar'),
      onTap: _openPanel,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: 48,
        child: Center(
          child: Container(
            height: compact ? 40 : 48,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: const Color(0xE6222222),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const Text(
                  '选集',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                Expanded(
                  child: Text(
                    !_completeCatalogue
                        ? ' · 完整目录暂不可用'
                        : widget.seriesStatus == null
                        ? ' · 全${widget.episodes.length}集'
                        : ' · ${widget.seriesStatus} · 全${widget.episodes.length}集',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                const Icon(
                  Icons.keyboard_arrow_up_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Positioned(
      left: insets.left + (compact ? 16 : 12),
      right: insets.right + (compact ? (_clearScreenAvailable ? 8 : 16) : 12),
      bottom: insets.bottom + (compact ? 12 : 8),
      child: compact
          ? Row(
              children: [
                Expanded(child: catalog),
                if (_clearScreenAvailable) ...[
                  const SizedBox(width: 4),
                  _clearScreenIcon(),
                ],
              ],
            )
          : catalog,
    );
  }

  Widget _clearScreenIcon() =>
      PlayletClearScreenButton(onTap: () => _setClearScreen(true));

  Widget _transport(EdgeInsets insets, bool landscape) => Positioned(
    left: insets.left + 8,
    right: insets.right + 8,
    bottom: insets.bottom + (landscape ? 0 : 74),
    child: SizedBox(
      key: const ValueKey('video-controls'),
      height: 61,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _transportButton(
            '上一集',
            Icons.skip_previous_rounded,
            widget.currentIndex > 0
                ? () => _selectEpisode(widget.currentIndex - 1)
                : null,
          ),
          _transportButton(
            '快退10秒',
            Icons.replay_10,
            widget.duration > Duration.zero ? () => _seekBy(-10) : null,
          ),
          _transportButton(
            _playbackRequested ? '暂停' : '播放',
            _playbackRequested ? Icons.pause_rounded : Icons.play_arrow_rounded,
            _togglePlayback,
          ),
          _transportButton(
            '快进10秒',
            Icons.forward_10,
            widget.duration > Duration.zero ? () => _seekBy(10) : null,
          ),
          _transportButton(
            '下一集',
            Icons.skip_next_rounded,
            widget.currentIndex < widget.episodes.length - 1
                ? () => _selectEpisode(widget.currentIndex + 1)
                : null,
          ),
          if (landscape) ...[
            Flexible(
              child: TextButton(
                onPressed: _showRatePicker,
                child: Text(
                  '${_rateLabel(_rate)}×',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
            Flexible(
              child: TextButton(
                onPressed: _openPanel,
                child: const Text(
                  '选集',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ],
          _transportButton(
            _fullScreen ? '退出全屏' : '全屏',
            _fullScreen ? Icons.fullscreen_exit : Icons.fullscreen,
            _toggleFullScreen,
          ),
        ],
      ),
    ),
  );

  Widget _transportButton(
    String tooltip,
    IconData icon,
    VoidCallback? onPressed,
  ) => SizedBox(
    width: 40,
    height: 48,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      color: Colors.white,
      disabledColor: Colors.white24,
      icon: Icon(icon, size: 25),
    ),
  );

  /// 当前播放档位的显示名（官方横屏/旧栏直接亮档名，如「720P」；
  /// `jj3/i.e` 选中后 C(resolution) 更新同一文本）。
  String _qualityLabel() {
    for (final variant in widget.qualityVariants) {
      if (variant.url == widget.currentQualityUrl) return variant.name;
    }
    return '清晰度';
  }

  /// 横屏底条（按 B站横屏播放器重排，落位取真机实测 dp）：
  /// - 时间行：`当前 / 总` 13sp 粗体（恒 `HH:MM:SS`，官方 `d7.o(sec, true)`），
  ///   从控制行里提出来、压到进度条上方；
  /// - 进度条：通栏橙色细轨（轨道 3 / 滑块 6），拖动中自动加粗；
  /// - 控制行：左「播放 / 下一集」，右「选集 / 倍速 / 清晰度」（清晰度在最右，
  ///   多档流在场才出现）；弹幕开关与设置收进右上角 ⋮ 面板。
  ///
  /// 与番茄官方横屏（时间在控制行内、130dp 两行）的差异：按用户选定的
  /// B站 形态重排，入口与语义一一对应，不新增数据源；官方那一行的评论
  /// 计数、弹幕输入框仍不显示（无发送接口，见诚实清单）。
  Widget _landscapeBar(EdgeInsets insets) => Positioned(
    key: const ValueKey('landscape-controls-layer'),
    left: 0,
    right: 0,
    bottom: 0,
    child: Container(
      height: insets.bottom + 132,
      padding: EdgeInsets.only(
        bottom: insets.bottom + 4,
        left: insets.left + 16,
        right: insets.right + 16,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0, .5, 1],
          colors: [Color(0x00000000), Color(0x66000000), Color(0xB3000000)],
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        // 通栏：进度条本身没有固有宽度，不 stretch 会被 Column 居中成 0 宽。
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 20,
            child: Row(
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
                    return Text(
                      key: const ValueKey('landscape-time'),
                      _hms(shown),
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        shadows: [_landShadow],
                      ),
                    );
                  },
                ),
                const Text(
                  ' / ',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.2,
                    color: Color(0x8CFFFFFF),
                    shadows: [_landShadow],
                  ),
                ),
                Text(
                  key: const ValueKey('landscape-total-time'),
                  _hms(widget.duration),
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.2,
                    color: Color(0xB3FFFFFF),
                    shadows: [_landShadow],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          // StorySeekBar 自带 30dp 命中高度：进度线本身压在中间。
          _landscapeSeekBar(),
          const SizedBox(height: 4),
          SizedBox(
            height: 40,
            child: Row(
              children: [
                _landIconButton(
                  'landscape-play',
                  _playbackRequested
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  _playbackRequested ? '暂停' : '播放',
                  _togglePlayback,
                  minSize: 40,
                ),
                const SizedBox(width: 8),
                if (widget.episodes.length > 1)
                  _landIconButton(
                    'landscape-next',
                    Icons.skip_next_rounded,
                    '下一集',
                    _nextEpisodeOrToast,
                    minSize: 40,
                  ),
                // 弹幕开关与弹幕设置都收进右上角 ⋮ 更多面板（横屏底条只留
                // 播放控制与选集/倍速/清晰度），避免底条挤成一排图标。
                const Spacer(),
                // B站 功能行序：字幕（无数据源，不做）→ 选集 → 倍速 →
                // 清晰度。倍速/清晰度各自开自己的档位面板：这两项已经写在
                // 底条上显示当前档，点它就是要换档，不该再绕进视频设置。
                if (widget.episodes.length > 1) ...[
                  _landText('landscape-episodes', '选集', _openPanel),
                  const SizedBox(width: 20),
                ],
                _landText(
                  'landscape-rate',
                  _rateText(_rate),
                  _showLandscapeRateSheet,
                ),
                if (widget.qualityVariants.length > 1) ...[
                  const SizedBox(width: 20),
                  _landText(
                    'landscape-quality',
                    _qualityLabel(),
                    _showLandscapeQualitySheet,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// 横屏右缘的「下一集」卡（B站横屏同款，只放右侧）。
  ///
  /// 卡片是 16:9 的横框（理想比例）：封面（竖版剧照）按 `cover` 铺进去后
  /// 纵向只露出约 1/3 的内容，底部压「下一集 / 第X集」两行字。
  ///
  /// 宽度另有 96dp 下限（右半出屏后可见半宽 ≥48dp 触控下限），所以高度在
  /// 48–53dp 的极端矮带里卡片会比 16:9 略方；这种带子再矮就直接不画。
  ///
  /// 位置：锁定按钮在场时排在它**正下方**（锁仍钉在右缘中点，不动），高度
  /// 由「锁底到计时间行」的剩余空间决定、不足就等比缩小；没接锁功能时仍在
  /// 顶栏与底条之间居中。竖版片源贴右黑边，横版/满宽片源叠在画面右缘内侧。
  /// 最后一集不摆。
  Widget _nextEpisodeCard({required Size window, required EdgeInsets insets}) {
    final next = widget.currentIndex + 1;
    if (next >= widget.episodes.length) return const SizedBox.shrink();
    final video = PlayerVideoLayout.calculate(
      window: window,
      insets: insets,
      videoSize: _videoSize,
      fit: PlayerVideoLayout.fitFor(
        fillScreen: widget.fillScreen,
        fullScreen: _fullScreen,
        windowed: _isWindowed(window),
      ),
      fullScreen: _fullScreen,
    ).video;
    // 顶栏（`insets.top + 行高`）与底条（`insets.bottom + 150`）占掉上下两截。
    // 行高与 `_topBar` 同源：大字号下顶栏会变高，卡片不能让进它的渐变里。
    final top = insets.top + _landscapeTopBarHeight;
    final bottom = insets.bottom + 150;
    final bandHeight = window.height - top - bottom;
    // 「放不下就不画」的唯一门在下面两条分支里（无锁分支 48dp，锁分支按锁底
    // 余量判），这里不再另设一道更松的阈值。
    // 底条里「计时间」那一行只在左侧有字，右侧整段是空的：卡片可以压到
    // 进度条上沿（`height - 84`）为止，只留 6dp 呼吸，不去碰进度条本身。
    // 这样锁下方 42dp 的空间能用满到 66dp，16:9 卡高才不至于太短。
    final cardBottomLimit = window.height - insets.bottom - 84;
    // 锁按钮钉在右缘垂直中点（48dp），**位置不动**；卡片排在它正下方。
    final lockTop = math.max(insets.top, (window.height - 48) / 2);
    final double cardTop;
    final double height;
    if (_landscapeLockShown) {
      cardTop = lockTop + 48 + 6;
      final available = cardBottomLimit - cardTop;
      // 锁下方塞不下「图 + 两行字」时宁可不摆，也不挤成一条缝。
      if (available < 48) return const SizedBox.shrink();
      // 空间不足就等比缩小（48–72dp），两行字始终完整。
      height = available.clamp(48.0, 72.0);
    } else {
      // 中间带连一张 48dp 的卡都放不下（大字号 + 极扁窗口）：宁可不画，
      // 也不给一张低于最小触控尺寸、比例被压扁的卡。
      if (bandHeight < 48) return const SizedBox.shrink();
      height = (bandHeight - 16).clamp(48.0, 72.0);
      cardTop = top + (bandHeight - height) / 2;
    }
    // 卡片是 16:9 的横框：封面是竖版剧照，`cover` 按宽度铺满后纵向只能露出
    // 约 1/3（9:16 的图放进 16:9 的框，可见高度 = 卡高的 1/3 左右），高度
    // 决定宽度，不再拉成横跨画面的长条。
    //
    // 右黑边宽度只用来给卡片限宽：黑边够宽（竖版片源）时不超过它；太窄
    // （16:9/更宽的片源）时按 200dp 封顶，卡片叠在画面右缘内侧。位置本身
    // 与黑边无关——见下面的 `right`（恒定推出半宽）。
    final bandWidth = window.width - insets.right - video.right;
    final maxWidth = bandWidth >= 96 ? bandWidth : 200.0;
    // 右半出屏后可见/可点的只有左半：宽度下限按「可见 ≥48dp」反推（≥96dp），
    // 空间极端时宁可略扁一点，也不做 44dp 的迷你热区。
    final width = math.max(96.0, math.min(height * 16 / 9, maxWidth));
    // 只留左半在屏内：`right` 是「距右缘的内缩量」，取负值才会把卡片推出
    // 右边缘半个宽度——右半溢出屏幕，露出的左半截仍带「下一集/第X集」。
    // 再让开右侧挖孔（`insets.right`）：挖孔区不承载可见内容，露出的半截
    // 要落在它左边，否则挖孔机型上会有 24–32dp 内容被切在孔里。
    // 纵向与锁定按钮的相对位置不变（仍排在它正下方）。
    final right = insets.right - width / 2;
    return Positioned(
      top: cardTop,
      right: right,
      width: width,
      height: height,
      child: Semantics(
        button: true,
        // 读屏要把「第N集」念出来：卡片上真正的信息是集数，不是「下一集」。
        label: '下一集，第${next + 1}集',
        // `excludeSemantics` 会丢掉子树的全部语义（含 GestureDetector 的
        // tap action），所以激活动作必须挂在 Semantics 自己身上，否则读屏
        // 能聚焦却点不动。
        onTap: () => unawaited(_selectEpisode(next)),
        excludeSemantics: true,
        child: GestureDetector(
          key: const ValueKey('landscape-next-card'),
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(_selectEpisode(next)),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 只露出封面 1/3：把图按「三倍卡高」铺进去、整体上移一个
                // 卡高，窗口正好切在中间那 1/3 上。竖版海报、横版横图都成立
                // （`cover` 先按三倍高度装填，再被卡片窗口裁掉上下两截）。
                Positioned(
                  left: 0,
                  right: 0,
                  top: -height,
                  height: height * 3,
                  child: PlayerCover(url: widget.coverUrl),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [.45, 1],
                      colors: [Colors.transparent, Color(0xE6000000)],
                    ),
                  ),
                ),
                Positioned(
                  left: 6,
                  // 只排进屏的可见左半（另一半在屏外）：elision 才会落在
                  // 屏内。大字号下「第100集」会被省略号规整截断，而不是被
                  // 屏幕边缘硬切掉半个字。
                  right: width / 2 + 6,
                  bottom: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '下一集',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.1,
                          color: Color(0xCCFFFFFF),
                        ),
                      ),
                      const SizedBox(height: 1),
                      // 极矮带里可见文字列只剩约 36dp：让集数等比缩到放得下，
                      // 而不是把「第100集」省略成「第…」。
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '第${next + 1}集',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            height: 1.2,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 官方横屏防误触锁（`fullscreen/d.J6()`，配置门 `landscape_func_config_v705
  /// .enable_lock`，默认关闭）：贴右缘垂直居中（B站横屏同位置，不再吊在
  /// 顶栏下面），36dp 的 `unlock_speed.json`（帧 0 解锁 / 帧 20 锁定）。
  /// 未锁定时随控件条出现，锁定后 5 秒自动隐藏，任意触摸把它重新唤出
  /// （`d.G6()`）。
  Widget _lockButton(Size window, EdgeInsets insets) {
    if (!widget.shortSeries ||
        !widget.landscapeLockEnabled ||
        !_isLandscape ||
        _clearScreen ||
        _panelOpen ||
        _overlayOpen ||
        !_ready) {
      return const SizedBox.shrink();
    }
    if (!_locked && !_visible) return const SizedBox.shrink();
    return Positioned(
      top: math.max(insets.top, (window.height - 48) / 2),
      right: insets.right + 4,
      child: IgnorePointer(
        ignoring: !_lockVisible,
        child: Semantics(
          button: true,
          label: _locked ? '解锁屏幕' : '锁定屏幕',
          child: GestureDetector(
            key: const ValueKey('landscape-lock'),
            behavior: HitTestBehavior.opaque,
            onTap: _toggleLock,
            // 官方对锁按钮注册了吞掉长按的监听器（`uk3/c.java:237-243`），
            // 避免长按穿透到画面的临时倍速。
            onLongPress: () {},
            child: SizedBox(
              width: 48,
              height: 48,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 300),
                opacity: _lockVisible ? 1 : 0,
                child: Center(
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Lottie.asset(
                      'assets/lottie/unlock_speed.json',
                      // 官方 `uk3/c.j(z)`：锁 → 从第 20 帧反向播，解锁 → 从 0 帧正向播。
                      controller: _lockController,
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stack) => Icon(
                        _locked ? Icons.lock_rounded : Icons.lock_open_rounded,
                        size: 28,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 官方横屏时长格式（`o2()` → `d7.o(sec, true)`）：恒 `HH:MM:SS`，
  /// 与共享的 `mm:ss` 格式器（音频页同源）分开。
  String _hms(Duration value) {
    final seconds = value.inSeconds.clamp(0, 0x7fffffff);
    String p(int v) => v.toString().padLeft(2, '0');
    return '${p(seconds ~/ 3600)}:${p((seconds % 3600) ~/ 60)}:${p(seconds % 60)}';
  }

  Widget _landIconButton(
    String key,
    IconData icon,
    String tooltip,
    VoidCallback onPressed, {
    double minSize = 32,
  }) => IconButton(
    key: ValueKey(key),
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    constraints: BoxConstraints(minWidth: minSize, minHeight: minSize),
    color: Colors.white,
    iconSize: 32,
    icon: Icon(icon, shadows: const [_landShadow]),
  );

  /// 横屏横排里的文字按钮。[minSize] 是命中区下限：横屏底条给 40，
  /// 分屏紧凑条只有 32 高，必须传 32 才不会撑破那一行。
  Widget _landText(
    String key,
    String label,
    VoidCallback onPressed, {
    double minSize = 40,
  }) => GestureDetector(
    key: ValueKey(key),
    behavior: HitTestBehavior.opaque,
    onTap: onPressed,
    child: ConstrainedBox(
      constraints: BoxConstraints(minWidth: minSize, minHeight: minSize),
      child: Align(
        widthFactor: 1,
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: Colors.white,
            shadows: [_landShadow],
          ),
        ),
      ),
    ),
  );

  /// 官方横屏文字/图标阴影（`c0i`/`c0h`：`@color/da`=#33000000，dx/dy 1、
  /// 半径 1）。

  /// 下一集（`a.java:963-976`）：未集则切集；最后一集 toast「当前已在
  /// 最后一集」（`@string/dxx`）。
  void _nextEpisodeOrToast() {
    if (widget.currentIndex < widget.episodes.length - 1) {
      _selectEpisode(widget.currentIndex + 1);
      return;
    }
    PlayerToast.show(context, '当前已在最后一集');
  }
}

// Both formatters are shared with the audio page (services/playback_format.dart)
// so the two players can never drift apart again.
String _rateLabel(double rate) => formatPlaybackRate(rate);

/// 官方旧栏 drawable/b2t.xml 的 28dp 倍速图标。
class _LegacyRatePainter extends CustomPainter {
  const _LegacyRatePainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 28, size.height / 28);
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(8.408, 7.35)
        ..cubicTo(5.331, 10.004, 5.331, 14.001, 5.331, 14.001)
        ..cubicTo(5.331, 18.787, 9.211, 22.667, 13.997, 22.667)
        ..cubicTo(18.784, 22.667, 22.664, 18.787, 22.664, 14.001)
        ..cubicTo(22.664, 9.214, 18.784, 5.334, 13.997, 5.334)
        ..cubicTo(13.997, 6.249, 13.997, 7.741, 13.997, 7.741),
      paint,
    );
    canvas.drawLine(
      const Offset(16.164, 11.834),
      const Offset(11.831, 16.167),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LegacyRatePainter oldDelegate) => false;
}

enum _PortraitSlot { information, fullscreen, comments }

class _PortraitControlsLayout extends MultiChildLayoutDelegate {
  _PortraitControlsLayout({required this.insets, required this.videoBottom});

  final EdgeInsets insets;
  final double videoBottom;

  @override
  void performLayout(Size size) {
    final width = math.max(0.0, size.width - insets.horizontal);
    final information = layoutChild(
      _PortraitSlot.information,
      BoxConstraints.tightFor(width: width),
    );
    final minimumTop = insets.top + 56;
    final informationTop = math.max(
      minimumTop,
      size.height - insets.bottom - 72 - information.height,
    );
    positionChild(
      _PortraitSlot.information,
      Offset(insets.left, informationTop),
    );

    // 竖版剧集不渲染全屏胶囊（`_hideFullscreenPill`），但评论钮可能仍在：
    // 两个 slot 各自独立判断，缺一个不能把另一个也丢掉。
    final hasPill = hasChild(_PortraitSlot.fullscreen);
    final hasComments = hasChild(_PortraitSlot.comments);
    if (!hasPill && !hasComments) return;
    final pill = hasPill
        ? layoutChild(
            _PortraitSlot.fullscreen,
            BoxConstraints(maxWidth: math.max(0.0, width - 144)),
          )
        : Size.zero;
    final comments = hasComments
        ? layoutChild(
            _PortraitSlot.comments,
            const BoxConstraints(maxWidth: 64),
          )
        : Size.zero;
    final actionHeight = math.max(pill.height, comments.height - 4);
    final maximumTop = math.max(minimumTop, informationTop - actionHeight - 16);
    final top = math.min(math.max(videoBottom + 20, minimumTop), maximumTop);
    if (hasPill) {
      positionChild(
        _PortraitSlot.fullscreen,
        Offset(insets.left + (width - pill.width) / 2, top),
      );
    }
    if (hasComments) {
      positionChild(
        _PortraitSlot.comments,
        Offset(size.width - insets.right - 4 - comments.width, top - 4),
      );
    }
  }

  @override
  bool shouldRelayout(_PortraitControlsLayout oldDelegate) =>
      insets != oldDelegate.insets || videoBottom != oldDelegate.videoBottom;
}

/// 官方倍速文案（`SingleVideoHolder.java:1155-1171`）：1.0 显示「倍速」，
/// 其余 `数值x`（如 `1.5x`）。
String _rateText(double rate) => rate == 1 ? '倍速' : '${_rateLabel(rate)}x';

/// 官方档位 chip 文案（`ShortSeriesMorePanelDialogV2.java:873-892`）：
/// `0.75x / 1x / 1.25x / 1.5x / 1.75x / 2x`。
String _rateChipLabel(double rate) => '${_rateLabel(rate)}x';

String _time(Duration value) => formatPlaybackTime(value);
