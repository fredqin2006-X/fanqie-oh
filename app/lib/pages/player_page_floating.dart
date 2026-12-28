part of 'player_page.dart';

class _FloatingAttempt {
  _FloatingAttempt(this.player, this.playerId);
  final NativePlayer player;
  final int playerId;
  final Completer<void> settled = Completer<void>();
  int? owner;
  bool retired = false;
}

/// HarmonyOS 后台小窗：过渡态申请，确认进后台后再显示，回前台即收起。
extension _PlayerPageFloating on _PlayerPageState {
  void _syncFloatingLifecycle(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed || AppLifecycleState.detached:
        unawaited(_stopFloating());
      case AppLifecycleState.inactive:
        // 必须趁应用仍属前台时申请；只是下拉通知栏时 resumed 会跟着来，
        // 小窗随即收起，全程不出现。
        if (_canFloat()) unawaited(_startFloating());
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        if (_floatingOwner case final int owner) {
          unawaited(NativePlayer.showFloating(owner));
        }
    }
  }

  /// 是否满足进悬浮窗的条件：开关开 + 正在播 + 播放器就绪。
  bool _canFloat() =>
      HarmonyFloatingWindow.supported &&
      !_floating &&
      !_externalPanelOpen &&
      !_switchingSeries &&
      HarmonyFloatingWindow.enabled.value &&
      _player != null &&
      _playing &&
      _error == null;

  String _episodeTitle() => _page.eps.isEmpty ? '' : _page.eps[_index].title;

  // Install attempt identity synchronously, before allocation or permissions.
  Future<void> _startFloating() {
    final pending = _pendingFloating;
    if (pending != null) return pending.settled.future;
    final player = _player;
    final playerId = player?.playerId;
    if (!_canFloat() ||
        _lastLifecycleState != AppLifecycleState.inactive ||
        player == null ||
        playerId == null) {
      return Future<void>.value();
    }
    final attempt = _FloatingAttempt(player, playerId);
    _pendingFloating = attempt;
    unawaited(_runFloatingStart(attempt));
    return attempt.settled.future;
  }

  bool _currentFloatingStart(_FloatingAttempt attempt) =>
      mounted &&
      identical(_pendingFloating, attempt) &&
      !attempt.retired &&
      identical(_player, attempt.player) &&
      attempt.player.playerId == attempt.playerId &&
      _canFloat() &&
      _lastLifecycleState != AppLifecycleState.resumed &&
      _lastLifecycleState != AppLifecycleState.detached;

  Future<void> _runFloatingStart(_FloatingAttempt attempt) async {
    var accepted = false;
    try {
      final owner = await NativePlayer.allocateFloatingOwner();
      attempt.owner = owner;
      if (!_currentFloatingStart(attempt)) return;
      final allowed = await NativePlayer.canDrawOverlays();
      // A permission result is not authority to start an FGS from hidden/paused.
      if (!allowed ||
          !_currentFloatingStart(attempt) ||
          _lastLifecycleState != AppLifecycleState.inactive) {
        return;
      }
      await NativePlayer.startFloating(
        owner: owner,
        playerId: attempt.playerId,
        title: _seriesTitle.isNotEmpty ? _seriesTitle : _page.title,
        episode: _episodeTitle(),
        playing: _playing,
        hasPrev: _index > 0,
        hasNext: _index + 1 < _page.eps.length,
        positionMs: attempt.player.position.inMilliseconds,
        durationMs: attempt.player.duration.inMilliseconds,
        videoWidth: attempt.player.videoWidth,
        videoHeight: attempt.player.videoHeight,
      );
      if (!_currentFloatingStart(attempt)) return;
      _floatingOwner = owner;
      _pendingFloating = null;
      accepted = true;
      NativePlayer.setFloatingCommandHandler(
        owner: owner,
        onAction: (action) => _handleFloatingRemoteAction(owner, action),
      );
      if (_lastLifecycleState == AppLifecycleState.hidden ||
          _lastLifecycleState == AppLifecycleState.paused) {
        await NativePlayer.showFloating(owner);
        if (!mounted ||
            _floatingOwner != owner ||
            _lastLifecycleState == AppLifecycleState.resumed ||
            _lastLifecycleState == AppLifecycleState.detached) {
          NativePlayer.clearFloatingCommandHandler(owner);
          await NativePlayer.stopFloating(owner);
        }
      }
    } catch (_) {
      // Unsuccessful/late starts compensate their own allocation in finally.
    } finally {
      final pauseOnFailure =
          !accepted &&
          _currentFloatingStart(attempt) &&
          (_lastLifecycleState == AppLifecycleState.hidden ||
              _lastLifecycleState == AppLifecycleState.paused);
      if (pauseOnFailure) {
        try {
          await attempt.player.pause();
        } catch (_) {}
      }
      if (identical(_pendingFloating, attempt)) _pendingFloating = null;
      if (attempt.owner case final int owner when !accepted) {
        await NativePlayer.stopFloating(owner);
      }
      attempt.settled.complete();
    }
  }

  Future<void> _retirePendingFloating() {
    final attempt = _pendingFloating;
    _pendingFloating = null;
    if (attempt == null) return Future<void>.value();
    attempt.retired = true;
    final owner = attempt.owner;
    return owner == null
        ? Future<void>.value()
        : NativePlayer.stopFloating(owner);
  }

  Future<bool> _keepBackgroundPlayback() async {
    final player = _player;
    await _pendingFloating?.settled.future;
    return mounted && identical(_player, player) && _floating;
  }

  Future<void> _stopFloating() {
    final pending = _retirePendingFloating();
    final owner = _floatingOwner;
    _floatingOwner = null;
    if (owner != null) NativePlayer.clearFloatingCommandHandler(owner);
    return Future.wait<void>([
      pending,
      if (owner != null) NativePlayer.stopFloating(owner),
    ]).then<void>((_) {});
  }

  // Established episode swaps retain the same service/focus owner.
  Future<void> _swapFloatingPlayer(NativePlayer player) async {
    final owner = _floatingOwner;
    final playerId = player.playerId;
    if (owner == null || playerId == null) return;
    try {
      await NativePlayer.swapFloatingPlayer(owner: owner, playerId: playerId);
    } catch (_) {
      if (_floatingOwner == owner) await _stopFloating();
      return;
    }
    if (!mounted || _floatingOwner != owner || !identical(_player, player)) {
      return;
    }
    await NativePlayer.updateFloating(
      owner: owner,
      episode: _episodeTitle(),
      playing: _playing,
      hasPrev: _index > 0,
      hasNext: _index + 1 < _page.eps.length,
      positionMs: player.position.inMilliseconds,
      durationMs: player.duration.inMilliseconds,
    );
  }

  void _handleFloatingRemoteAction(int owner, String action) {
    if (!mounted || _floatingOwner != owner) return;
    final player = _player;
    switch (action) {
      case 'playPause':
        if (player == null) return;
        if (_playing) {
          unawaited(player.pause());
        } else {
          unawaited(player.play());
        }
      case 'prev':
        if (_index > 0) unawaited(_selectEpisode(_index - 1));
      case 'next':
        if (_index + 1 < _page.eps.length) {
          unawaited(_selectEpisode(_index + 1));
        }
      case 'stop':
        if (player != null) unawaited(player.pause());
        unawaited(_stopFloating());
      case 'fullscreen':
        unawaited(_stopFloating());
    }
  }
}
