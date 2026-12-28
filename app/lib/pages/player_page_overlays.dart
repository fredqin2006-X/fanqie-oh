part of 'player_page.dart';

/// 播放页的详情装饰、弹幕、评论/热评、面板偏好与二级页面/分屏联动。
extension _PlayerPageOverlays on _PlayerPageState {
  /// 底部 band 装饰，一个 `seriesDetail` 请求全出：完结状态
  /// （`series_status`：官方 `SeriesStatus` 1=已完结/0=更新中/3=今日更新/
  /// 4=断更）、原著书卡（`video_relate_book`）与评论计数
  /// （`comment_cnt`，官方入口「评论/抢首评」的判据）。
  /// 自吞异常——band 是装饰，接口再差也不能影响播放。
  Future<void> _loadBandExtras() async {
    final initial = _page.initialSeriesDetail;
    final series = initial != null && !initial.isEmpty
        ? initial
        : await (_page.seriesLoader?.call(_page.bookId) ??
                  ApiClient.instance.seriesDetail(_page.bookId))
              .catchError((Object _) => SeriesDetail.empty);
    if (!mounted) return;
    // 评论计数与评论入口同源：有计数才显示入口（官方该项默认 gone，
    // 由数据驱动显隐，见 res/layout/cjs.xml:11 与 SeriesCommentView.java:479-491）。
    if (series.commentCount > 0) _commentCount = series.commentCount;
    final status = switch (series.status) {
      1 => '已完结',
      0 => '连载中',
      3 => '今日更新',
      4 => '断更',
      _ => null,
    };
    final book = series.originalBook;
    final episodes = series.episodeCount > 0
        ? series.episodeCount
        : _page.eps.length;
    _setState(() {
      _seriesDetail = series;
      _seriesStatus = status;
      _seriesTitle = series.title;
      _seriesCover = series.cover;
      _episodeLabel = !hasCompleteEpisodeCatalogue(_page.eps)
          ? '完整目录暂不可用'
          : seriesEpisodeLabel(
              status: series.status,
              count: episodes,
              currentIndex: _index,
            );
      _commentCount = series.commentCount;
      _originalBook = book == null
          ? null
          : RelatedWork(
              kind: 'book',
              id: book.id,
              title: book.title,
              cover: book.cover,
              label: '原著小说',
            );
    });
  }

  /// 官方右栏评论入口：竖屏走底部评论面板（`CommentDialogHelper`）。
  /// 面板数据走短剧剧评链路（`gx1/m.java:168-181`），与播放页共用剧集 id。
  Future<void> _withPlayerOverlay(Future<void> Function() open) async {
    if (_externalPanelOpen || _switchingSeries || !mounted) return;
    _setState(() => _externalPanelOpen = true);
    try {
      await open();
    } finally {
      if (mounted) _setState(() => _externalPanelOpen = false);
    }
  }

  /// Pause the player while a route pushed from this page is on top, and
  /// resume on return if the page still shows the same episode with the
  /// same player.
  ///
  /// In-app pushes do not change AppLifecycleState, so without this the
  /// video keeps playing behind DetailPage / ReaderPage / AudioPage
  /// (#39). Callers that drive their own load from the pushed route
  /// (detail's onPlayEpisode / onOpenRelatedSeries) update [_index] /
  /// [_switchingSeries] / [_player] synchronously on pop, so the guards
  /// below see their effect before resuming and the resume never fights
  /// their load. A pause failure must not block the navigation.
  Future<void> _pauseWhileRouteOnTop(Future<void> Function() push) async {
    final player = _player;
    final wasPlaying = _playing;
    final indexBefore = _index;
    if (player != null && wasPlaying) {
      try {
        await player.pause();
      } catch (_) {
        // Best-effort: the route still opens; a failed pause only means
        // the video may keep playing behind it.
      }
    }
    if (!mounted) return;
    await push();
    if (!mounted || !wasPlaying) return;
    if (!identical(_player, player)) return;
    if (_index != indexBefore || _switchingSeries) return;
    await player?.play();
  }

  /// 标题行「剧名 >」→ 剧集详情页（官方 `ql3/v0.a1()` 默认分支：
  /// `openShortSeriesDetailActivity`，页面名 `series_detail`）。
  ///
  /// 详情页在上时暂停播放，返回后按原状态续看；从详情再往深走（关联
  /// 原著 → 阅读/听书）时视频也不会在下面一直播（#39）。
  /// 详情页点「继续播放/选集」只是关掉详情并切集，不叠第二个播放器。
  void _openSeriesDetail() {
    if (!_page.shortSeries || _page.bookId.isEmpty) return;
    unawaited(
      _withPlayerOverlay(
        () => _pauseWhileRouteOnTop(
          () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => SeriesDetailPage(
                seriesId: _page.bookId,
                kind: _page.kind,
                title: _seriesTitle,
                cover: _seriesCover,
                episodes: _page.eps,
                qualities: _currentSource?.variants ?? const [],
                startIndex: _index,
                watchedIds: _watchedIds,
                initialDetail: _seriesDetail,
                historyStore: _page.historyStore,
                hasPlaybackProgress:
                    (_player?.position.inMilliseconds ?? 0) > 0,
                seriesLoader: _page.seriesLoader,
                onOpenRelatedSeries: (entry) {
                  Navigator.of(context).pop();
                  unawaited(_switchRelatedSeries(entry));
                },
                onPlayEpisode: (index) {
                  // 详情页就在本播放器之上，pop 一次即回到播放页。
                  Navigator.of(context).pop();
                  if (index != _index) _selectEpisode(index);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openRelatedSeries() => _withPlayerOverlay(() async {
    // 横屏与选集抽屉/视频设置同一形态：右侧面板（宽屏上的底部弹层会被拉
    // 成一条通栏）。竖屏仍是官方底部 sheet。
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final entry = landscape
        ? await RelatedSeriesSheet.showSidePanel(context, _page.bookId)
        : await RelatedSeriesSheet.show(context, _page.bookId);
    if (entry != null && mounted) await _switchRelatedSeries(entry);
  });

  Future<void> _switchRelatedSeries(RelatedSeries entry) async {
    if (!mounted ||
        _switchingSeries ||
        entry.unavailable ||
        entry.id == _page.bookId) {
      return;
    }
    _setState(() => _switchingSeries = true);
    final wasPlaying = _playing || _initVideo;
    // Persist before detaching; no old decoder or late autoplay may survive
    // into the next series. Keep the route alive: replacing it would complete
    // the feed's awaited push early and restart its inline player underneath.
    ++_loadGeneration;
    _pendingAutoplay = null;
    _prefetchTimer?.cancel();
    _progressTimer?.cancel();
    _dropWarm();
    _watchTime.stop();
    _loadTrace?.finish('relatedSeries');
    try {
      // Capture progress synchronously, then release even if storage is slow.
      final saved = _persistProgress();
      await _teardownPlayer();
      await saved;
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => SeriesDetailPage(
            seriesId: entry.id,
            kind: entry.kind,
            title: entry.title,
            cover: entry.cover,
            historyStore: _page.historyStore,
            seriesLoader: _page.seriesLoader,
          ),
        ),
      );
    } finally {
      if (mounted) {
        _setState(() => _switchingSeries = false);
        await _loadVideo(autoplay: wasPlaying);
      }
    }
  }

  void _openComments() {
    if (!_page.shortSeries) return;
    unawaited(
      _withPlayerOverlay(
        () => PlayletCommentPanel.show(
          context,
          seriesId: _page.bookId,
          total: _commentCount,
        ),
      ),
    );
  }

  /// 热评数据：官方与评论计数同源（`comment/list` 的
  /// `comment_source=4/count=20` 那次请求，`a13/w.java:563-599`），
  /// 本地筛出 `dataType in {4,9}` 的条目。best-effort：失败就不显示胶囊。
  ///
  /// 请求按**当前集**的 vid 取（官方 `groupID = jVar.y()` 是单集 vid），
  /// 切集重拉；晚到的旧集响应按 vid 丢弃。
  Future<void> _loadHotComments() async {
    if (!_page.shortSeries || _page.bookId.isEmpty) return;
    final vid = _page.eps.isEmpty ? '' : _page.eps[_index].itemId;
    try {
      final loader = _page.hotCommentsLoader;
      final page = loader != null
          ? await loader(_page.bookId, vid)
          : await ApiClient.instance.playletHotComments(_page.bookId, vid: vid);
      final current = _page.eps.isEmpty ? '' : _page.eps[_index].itemId;
      if (!mounted || current != vid) return;
      _setState(() {
        if (page.totalCount > 0) _commentCount = page.totalCount;
        _hotComments = page.hotComments;
      });
    } catch (_) {
      // 热评是装饰，接口失败不能影响播放。
    }
  }

  /// 热评点击：官方的联动是发 `show_hot_comment_dialog` 并带
  /// `hot_comment_id`/`hot_reply_id`（Reply 型用父评论 id 当
  /// `hot_comment_id`）。本地等价是打开评论面板并滚到该条；
  /// Reply 型再带回复 id，面板自动进楼并用 source=1002 定位楼层。
  void _openHotComment(PlayletComment comment) {
    final isReply = comment.dataType == UgcRelativeType.reply;
    final target = isReply ? comment.parentCommentId : comment.id;
    unawaited(
      _withPlayerOverlay(
        () => PlayletCommentPanel.show(
          context,
          seriesId: _page.bookId,
          total: _commentCount,
          focusCommentId: target,
          focusReplyId: isReply ? comment.id : '',
        ),
      ),
    );
  }

  /// 读取持久化的已看集，并把旧历史记录迁移一次。
  ///
  /// 迁移只标记**旧记录里那一集**，绝不补造中间的集（工单 F07 的硬要求）。
  Future<void> _loadWatched() async {
    if (!_page.shortSeries || _page.bookId.isEmpty) return;
    try {
      final saved = await _history.load(_page.bookId);
      final migrated = await _watched.migrateFromHistory(
        seriesId: _page.bookId,
        saved: saved,
        episodes: _page.eps,
      );
      final ids = await _watched.ids(_page.bookId);
      if (!mounted) return;
      _setState(
        () => _watchedIds = migrated.isEmpty ? ids : {...ids, ...migrated},
      );
    } catch (_) {
      // 已看标记是装饰，读不到就当没有。
    }
  }

  /// 标记一集已看（按剧集 id）。同一集只写一次存储：进度保存点里
  /// 含 5 秒定时器，不去重会反复落盘。
  Future<void> _markWatched(int index) async {
    if (!_page.shortSeries ||
        _page.bookId.isEmpty ||
        index < 0 ||
        index >= _page.eps.length) {
      return;
    }
    final id = _page.eps[index].itemId;
    if (id.isEmpty || _watchedIds.contains(id)) return;
    // 进度保存点会在页面销毁（dispose）时触发，元素已 defunct，
    // 不能 setState；直接改字段，可见态由下一次既有 rebuild 带出。
    _watchedIds = {..._watchedIds, id};
    await _watched.mark(_page.bookId, [id]);
  }

  /// 更多面板的两个开关：画面撑满读 SP，默认静音取进程内静态值。
  ///
  /// 两者都只改播放器的表现，不动进度：官方切换后不 pause 也不 seek
  /// （画面撑满 `FillScreenDataManager`；默认静音 `tm3/b`）。
  /// 仅在首次或方向变化时重读，并用代际号防止迟到读盘回滚用户手动切换。
  Future<void> _loadPanelPreferences({required bool portrait}) async {
    if (_panelPrefsOrientation == portrait) return;
    _panelPrefsOrientation = portrait;
    final generation = ++_panelPrefsGeneration;
    final fillScreen = await PlayerPanelPreferences.loadFillScreen(
      portrait: portrait,
    );
    if (!mounted || generation != _panelPrefsGeneration) return;
    _setState(() {
      _fillScreen = fillScreen;
      _defaultMute = PlayerPanelPreferences.defaultMute;
    });
  }

  void _setFillScreen(bool enabled) {
    ++_panelPrefsGeneration;
    _setState(() => _fillScreen = enabled);
    unawaited(PlayerPanelPreferences.saveFillScreen(enabled));
  }

  void _setDefaultMute(bool enabled) {
    ++_panelPrefsGeneration;
    _setState(() => _defaultMute = enabled);
    PlayerPanelPreferences.setDefaultMute(enabled);
    // 官方默认静音是「起播时的音量」，切换时立刻作用到当前播放器，
    // 与官方「开启时默认静音/关闭默认静音」的即时反馈一致。
    final level = enabled ? 0.0 : PlayerPanelPreferences.takeUnmuteLevel();
    final player = _player;
    if (player != null) {
      unawaited(
        player.setVolume(level).catchError((Object _) {
          // 音量设置失败不影响播放，也不该冒泡到 onError。
        }),
      );
    }
  }

  /// 桌面音量条/快捷键：档位记进 [PlayerPanelPreferences]，换集后的新播放器
  /// 沿用这一档；拖到 0 等同开启静音，拖离 0 等同解除静音。
  Future<void> _setPlaybackVolume(double value) async {
    ++_panelPrefsGeneration;
    PlayerPanelPreferences.selectVolume(value);
    final mute = PlayerPanelPreferences.defaultMute;
    if (mute != _defaultMute && mounted) _setState(() => _defaultMute = mute);
    await _player?.setVolume(value.clamp(0.0, 1.0).toDouble());
  }

  /// 官方开关落盘（`video_danmaku_switch_sp`）。开关状态就绪后才允许
  /// 发首批请求：关闭弹幕的用户一条请求都不该有（官方禁用时根本不建
  /// 弹幕视图）。
  Future<void> _loadDanmakuPreference() async {
    final enabled = await DanmakuPreference.load();
    if (!mounted) return;
    _setState(() => _danmakuEnabled = enabled);
    _danmakuLoader.setEnabled(enabled);
    if (enabled) _loadDanmaku();
  }

  /// 弹幕设置（官方 `danmaku_config`）：字号/透明度/速度/行数横竖屏密度。
  Future<void> _loadDanmakuSettings() async {
    final settings = await DanmakuSettings.load();
    if (!mounted) return;
    _setState(() => _danmakuSettings = settings);
  }

  /// 弹幕取数的默认实现：每次请求挂一个取消柄，切集/销毁时作废在飞
  /// 请求（`ApiClient.withCancellation` 的既有机制，不另建链路）。
  Future<PlayletCommentPage> _fetchDanmaku(DanmakuFetchRequest request) {
    final flight = BackendRequest();
    _danmakuFlight = flight;
    return ApiClient.instance.withCancellation(flight, () {
      return ApiClient.instance.playletDanmaku(
        request.vid,
        seriesId: _page.bookId,
        startOffsetMs: request.startOffsetMs,
        duration: _duration,
        cursor: request.cursor,
      );
    });
  }

  /// 官方取数（`DanmakuRequestHelper.java:314-329`）：`:group_id` 是当前
  /// vid，剧集 id 进 `business_param.book_id`，时间毫秒。best-effort：
  /// 失败不显示弹幕，不影响播放。调度（预取/补数/竞态）都在
  /// [DanmakuLoader] 里。
  void _loadDanmaku() {
    if (!_page.shortSeries || _page.eps.isEmpty) return;
    final vid = _page.eps[_index].itemId;
    if (vid.isEmpty) return;
    _danmakuFlight?.cancel();
    _danmakuFlight = null;
    // 首批按官方 ON_VIDEO_PLAY 在起始位置取数：初始与切集都是 0，
    // 开关重新打开时按当前集的播放位置续取。历史进度如果已经知道、
    // 但播放器还没把这一集标成活跃，用记下的恢复位置，避免先向 0ms
    // 要一页然后被 hasMore=false 卡住。
    final resumed = _activeIndex == _index;
    final resumeMs = _danmakuResumeIndex == _index ? _danmakuResumeMs : null;
    _danmakuResumeIndex = null;
    _danmakuResumeMs = null;
    final startMs = resumed
        ? (_player?.position.inMilliseconds ?? 0)
        : (resumeMs ?? 0);
    _danmakuLoader.reset(vid: vid, startMs: startMs < 0 ? 0 : startMs);
  }

  void _rememberDanmakuResume(int index, int positionMs) {
    if (!_page.shortSeries || positionMs <= 0) return;
    if (index < 0 || index >= _page.eps.length) return;
    if (_danmakuLoader.videoId == _page.eps[index].itemId) return;
    _danmakuResumeIndex = index;
    _danmakuResumeMs = positionMs;
  }

  /// chrome 上报的最终 seek 目标（官方 `ON_SEEK_FINISH`）：调度器自行
  /// 判断目标是否已被覆盖、是否需要清游标重拉。
  void _onDanmakuSeek(Duration target) {
    if (!_page.shortSeries) return;
    _danmakuLoader.onSeek(target.inMilliseconds);
  }

  /// 官方开关切换：落盘 + Toast 文案（`i95/i.java:339-346`）。重新打开时
  /// 调度器整池重灌，按当前播放位置续取（官方重新 start 的语义）。
  Future<void> _toggleDanmaku() async {
    final enabled = !_danmakuEnabled;
    _setState(() => _danmakuEnabled = enabled);
    _danmakuLoader.setEnabled(enabled);
    if (enabled) _loadDanmaku();
    await DanmakuPreference.save(enabled);
    if (!mounted) return;
    PlayerToast.show(
      context,
      enabled ? danmakuEnabledToast : danmakuDisabledToast,
    );
  }

  /// 选集面板头部下方的关联原著（官方 `a1.java:1819-1828`）。
  ///
  /// 官方三个条件都要满足：配置 `relate_book_in_episodes_dialog`（默认关）、
  /// `videoRelateBook.bookInfo` 非空、且不在 `SeriesDeliverUserRelateBookRevert`
  /// 的回滚实验里。本地只有前两条可判，第三条的开关未接入。
  EpisodeRelateBook? get _episodeRelateBook {
    if (!PlayerStyleConfig.instance.relateBookInEpisodesDialog) return null;
    return _relateBook;
  }

  EpisodeRelateBook? get _relateBook {
    final book = _originalBook;
    if (book == null) return null;
    return EpisodeRelateBook(id: book.id, title: book.title, cover: book.cover);
  }

  /// 原著书卡点击 → 原著详情页（audio 页同一条 MediaItem 跳转链路）。
  ///
  /// 进详情前暂停，返回后按原状态续看；否则视频会在书详情乃至从详情
  /// 再进的阅读/听书下面一直播（#39）。
  void _openOriginalBook() {
    final book = _originalBook;
    if (book == null) return;
    unawaited(
      _pauseWhileRouteOnTop(
        () => openBookDetail(
          context,
          MediaItem(
            id: book.id,
            title: book.title,
            cover: book.cover,
            author: '',
            badge: book.label,
            ep: '',
            kind: 'book',
          ),
        ),
      ),
    );
  }

  /// 分屏下半区（竖屏）/ 右侧栏（横屏）。非短剧返回 null，chrome 自动
  /// 退回沉浸式整屏；桌面走 [DesktopVideoChrome]，不会走到这里。
  Widget? _buildSplitPanel() {
    if (!_page.shortSeries) return null;
    final relatedSeries = (_seriesDetail?.hasRelatedSeries ?? false)
        ? () => unawaited(_openRelatedSeries())
        : null;
    final hasEpisodes = _page.eps.isNotEmpty;
    return PlayerSplitPanel(
      seriesId: _page.bookId,
      title: _seriesTitle.isNotEmpty ? _seriesTitle : _page.title,
      cover: ApiClient.instance.absoluteUrl(_seriesCover),
      episodeLabel: _episodeLabel,
      status: _seriesStatus,
      synopsis: _seriesDetail?.intro ?? '',
      episodes: _page.eps,
      currentIndex: _index,
      playingIndex: _activeIndex,
      playing: _playing,
      watched: watchedIndexes(_watchedIds, _page.eps),
      commentCount: _commentCount,
      onSelectEpisode: (index) => unawaited(_selectEpisode(index)),
      onOpenSeriesDetail: _page.bookId.isEmpty ? null : _openSeriesDetail,
      onOpenRelatedSeries: relatedSeries,
      // 简介不是选集弹窗，不受 relate_book_in_episodes_dialog 的实验门控制。
      relateBook: _relateBook,
      onOpenRelateBook: _relateBook == null ? null : _openOriginalBook,
      onOpenListenMode: hasEpisodes ? () => unawaited(_openListenMode()) : null,
      onOpenDownload: hasEpisodes
          ? () => unawaited(_openDownloadSheet())
          : null,
      // 分屏里发评论/加载分页后，页面的评论入口计数（整屏右栏与热评弹窗）
      // 也要跟上，不能只更新下半区 Tab。
      onCommentTotalChanged: (total) {
        if (!mounted || total <= 0 || total == _commentCount) return;
        _setState(() => _commentCount = total);
      },
    );
  }

  /// 选集下载弹窗（官方 `jm3.u` 的面板行语义）：先把剧集目录交给下载
  /// 引擎，弹窗内选集并入队；管理页从弹窗头部进入。
  Future<void> _openDownloadSheet() async {
    await DramaDownloadSheet.show(
      context,
      seriesId: _page.bookId,
      kind: _page.kind,
      title: _seriesTitle,
      cover: _page.cover,
      episodes: _page.eps,
      currentIndex: _index,
      // 画质只列这部剧真实给到的档位，避免"选了 720 实际只有 360"。
      qualities: _currentSource?.variants ?? const [],
    );
  }

  /// 听视频（官方 `jm3.d0.y()` 的听书模式页语义）：视频页暂停，推入独立
  /// 听书页；关闭时把「听到哪一集 + 进度」写回视频页续看（官方的
  /// `sync_progress_strategy_listen_mode` 进度同步的本地等价）。
  Future<void> _openListenMode() => _withPlayerOverlay(_pushListenMode);

  Future<void> _pushListenMode() async {
    final stopped = _stopFloating();
    final player = _player;
    final wasPlaying = _playing;
    if (player != null) await player.pause();
    // 听视频接手播放：先收起小窗，避免两个播放面同时占着播放器。
    await stopped;
    if (!mounted) return;
    final result = await Navigator.of(context).push<(int, Duration)>(
      MaterialPageRoute<(int, Duration)>(
        builder: (_) => ListenModePage(
          seriesTitle: _seriesTitle,
          coverUrl: _page.cover,
          episodes: _page.eps,
          initialIndex: _index,
          resolveSource: _resolveSource,
        ),
      ),
    );
    if (!mounted || player == null) return;
    final (listenIndex, position) = result ?? (_index, Duration.zero);
    final targetIndex = listenIndex >= 0 && listenIndex < _page.eps.length
        ? listenIndex
        : _index;
    if (targetIndex != _index) {
      // 听书页自动连播跨了集：切到那一集，进度由 _loadVideo 消费
      // [_listenResume] 恢复；起播交给切集链路自己的自动播放。
      if (position > Duration.zero) _listenResume = (targetIndex, position);
      await _selectEpisode(targetIndex);
      return;
    }
    if (position > Duration.zero) {
      await player.seek(position);
    }
    if (wasPlaying) await player.play();
  }
}
