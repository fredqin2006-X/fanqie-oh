part of '../video_player_chrome.dart';

extension _VideoPlayerChromeIosMedia on _VideoPlayerChromeState {
  // MARK: - iOS 媒体会话（锁屏 / 控制中心 / 耳机键）

  /// 接管 MPRemoteCommandCenter。
  ///
  /// 听书链路（AudioPlaybackController）也接同一套桥；播放页进来时直接
  /// 申请独立的 owner，离开时只在自己仍拥有会话时清理，
  /// 因此从播放页进听书页不会因为播放页 dispose 而丢掉会话。
  void _attachIosMediaSession() {
    if (!isIOSPlatform) return;
    _iosMediaArmed = true;
    widget.player?.iosMediaOwner = _iosMediaOwner;
    widget.player?.iosMediaAction = _handleIosMediaAction;
    if (widget.player?.playWhenReady ?? false) {
      IosAudioSession.claim(
        owner: _iosMediaOwner,
        onAction: _handleIosMediaAction,
      );
    }
    _publishIosMedia(force: true);
  }

  void _detachIosMediaSession() {
    if (!_iosMediaArmed) return;
    _iosMediaArmed = false;
    unawaited(IosAudioSession.stop(owner: _iosMediaOwner));
  }

  /// 耳机键 / 锁屏 / 控制中心的动作。
  ///
  /// 不能复用 _togglePlayback：那条路径带 _appActive 等前台态门禁，
  /// 而在锁屏或后台正是需要它工作的时候。
  void _handleIosMediaAction(String action, int? positionMs) {
    final player = widget.player;
    if (player == null || !_ready || !IosAudioSession.owns(_iosMediaOwner)) {
      return;
    }
    if (action != 'interruptionPause' && action != 'interruptionResume') {
      IosAudioSession.cancelInterruption(_iosMediaOwner);
    }
    switch (action) {
      case 'interruptionResume':
      case 'play':
        unawaited(_control((p) => p.play()));
      case 'interruptionPause':
        _resumeOnForeground = false;
        unawaited(_control((p) => p.pauseForInterruption()));
      case 'pause':
        _resumeOnForeground = false;
        unawaited(_control((p) => p.pause()));
      case 'playPause':
        final pause = _playbackRequested;
        unawaited(_control((p) => pause ? p.pause() : p.play()));
      case 'next':
        unawaited(_selectEpisode(widget.currentIndex + 1));
      case 'prev':
        unawaited(_selectEpisode(widget.currentIndex - 1));
      case 'seek':
        if (positionMs == null) return;
        final total = widget.duration.inMilliseconds;
        final clamped = total > 0 ? positionMs.clamp(0, total) : positionMs;
        final target = Duration(milliseconds: clamped);
        _position.value = target;
        widget.onSeeked?.call(target);
        unawaited(_control((p) => p.seek(target)));
      case 'stop':
        _resumeOnForeground = false;
        unawaited(_control((p) => p.pause()));
        unawaited(IosAudioSession.stop(owner: _iosMediaOwner));
        return;
      default:
        return;
    }
    _publishIosMedia(force: true);
  }

  /// 把当前进度与剧集信息推给系统。原生每收到一次就重写锁屏卡片；
  /// 进度流是 200ms 一条，这里节流到 1 秒（force 用于状态切换）。
  void _publishIosMedia({bool force = false}) {
    if (!_iosMediaArmed || !IosAudioSession.owns(_iosMediaOwner)) return;
    final now = DateTime.now();
    final previous = _lastIosMediaPush;
    if (!force &&
        previous != null &&
        now.difference(previous) < const Duration(seconds: 1)) {
      return;
    }
    _lastIosMediaPush = now;
    final index = widget.currentIndex;
    final episodes = widget.episodes;
    final episode = index >= 0 && index < episodes.length
        ? episodes[index].title
        : widget.episodeLabel;
    unawaited(
      IosAudioSession.update(
        owner: _iosMediaOwner,
        title: widget.seriesTitle.isNotEmpty
            ? widget.seriesTitle
            : widget.title,
        episode: episode,
        cover: widget.seriesCover,
        playing:
            (widget.player?.playWhenReady ?? widget.playing) &&
            !(widget.player?.completed ?? false),
        positionMs: _position.value.inMilliseconds,
        durationMs: widget.duration.inMilliseconds,
        rate: _rate,
        hasPrev: index > 0,
        hasNext: index + 1 < episodes.length,
        mode: 'video',
      ),
    );
  }
}
