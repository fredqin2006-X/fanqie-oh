part of 'player_page.dart';

/// 播放页的 Android 画中画（PiP）生命周期。
extension _PlayerPageWindowing on _PlayerPageState {
  /// Whether playback still counts as foreground. Android PiP pauses the
  /// Activity (Flutter sees inactive/paused) while the small window keeps
  /// playing, so PiP must count as active — the same rule
  /// [VideoPlayerChrome] already applies. A detached state still stops.
  bool _playbackActive(AppLifecycleState? state) =>
      playbackAppIsActive(state) ||
      (state != AppLifecycleState.detached &&
          (_floating || PipService.instance.inPictureInPicture.value));

  void _onPictureInPictureChanged() {
    if (PipService.instance.inPictureInPicture.value) {
      _pipEntryPending = false;
      if (_externalPanelOpen) unawaited(Navigator.maybePop(context));
    }
    if (mounted) _setState(() {});
    // Android may report the lifecycle change before or after the PiP flag,
    // and episode completion can land in between. Reconcile here as well so
    // the next episode starts in PiP without waiting for the user to expand.
    _syncWatchClock();
    _resumePendingAutoplay();
    _updatePrefetch();
  }

  Future<void> _loadPictureInPictureSupport() async {
    final supported = await PipService.instance.supported();
    if (!mounted || _pipSupported == supported) return;
    _setState(() => _pipSupported = supported);
  }

  Future<void> _enterPictureInPicture() async {
    if (_pipEntryPending || PipService.instance.inPictureInPicture.value) {
      return;
    }
    final pip = PipService.instance;
    if (!await pip.supported()) {
      if (mounted) PlayerToast.show(context, '此设备不支持画中画');
      return;
    }
    if (!mounted) return;
    final player = _player;
    if (player == null || player.videoWidth <= 0 || player.videoHeight <= 0) {
      PlayerToast.show(context, '视频尚未就绪，暂时无法进入小窗');
      return;
    }
    _setState(() {
      _pipSupported = true;
      _pipEntryPending = true;
    });
    try {
      // Mount the Hybrid Composition PiP SurfaceView for one frame before
      // requesting system PiP so ExoPlayer hands off before window resize.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final current = _player;
      if (current == null ||
          current.videoWidth <= 0 ||
          current.videoHeight <= 0) {
        PlayerToast.show(context, '视频尚未就绪，暂时无法进入小窗');
        return;
      }

      final dimensions = pipDisplayDimensions(
        current.videoWidth,
        current.videoHeight,
        current.videoRotationCorrection,
      );
      final entered = await pip.enter(
        auto: PlayerPreferences.pictureInPictureAutoEnter,
        width: dimensions.width,
        height: dimensions.height,
        sourceRect: _pictureInPictureSourceRect(),
      );
      if (!entered && mounted) {
        PlayerToast.show(context, '无法进入画中画，请稍后重试');
      }
    } catch (_) {
      if (mounted) PlayerToast.show(context, '无法进入画中画，请稍后重试');
    } finally {
      if (!PipService.instance.inPictureInPicture.value) {
        if (mounted) {
          _setState(() => _pipEntryPending = false);
        } else {
          _pipEntryPending = false;
        }
      }
    }
  }

  void _schedulePictureInPictureUpdate() {
    if (!isAndroidPlatform || _pipSupported != true || _pipUpdateScheduled) {
      return;
    }
    _pipUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pipUpdateScheduled = false;
      if (!mounted) return;
      final player = _player;
      if (player == null || player.videoWidth <= 0 || player.videoHeight <= 0) {
        return;
      }
      final dimensions = pipDisplayDimensions(
        player.videoWidth,
        player.videoHeight,
        player.videoRotationCorrection,
      );
      final auto = PlayerPreferences.pictureInPictureAutoEnter;
      final sourceRect = _pictureInPictureSourceRect();
      final update = (
        width: dimensions.width,
        height: dimensions.height,
        auto: auto,
        sourceRect: sourceRect,
      );
      if (_lastPipUpdate == update) return;
      _lastPipUpdate = update;
      unawaited(
        PipService.instance
            .update(
              auto: update.auto,
              width: update.width,
              height: update.height,
              sourceRect: update.sourceRect,
            )
            .then((ok) {
              if (!ok && _lastPipUpdate == update) _lastPipUpdate = null;
            }),
      );
    });
  }

  Rect? _pictureInPictureSourceRect() {
    final context = _pipVideoRectKey.currentContext;
    if (context == null) return null;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    final logicalRect =
        renderObject.localToGlobal(Offset.zero) & renderObject.size;
    final scale = MediaQuery.devicePixelRatioOf(context);
    return Rect.fromLTRB(
      logicalRect.left * scale,
      logicalRect.top * scale,
      logicalRect.right * scale,
      logicalRect.bottom * scale,
    );
  }
}
