part of 'player_page.dart';

/// The error event owns this snapshot; history and the periodically sampled
/// Dart position must not replace the failing native position.
class _DecoderRecovery {
  _DecoderRecovery({
    required this.source,
    required this.oldPlayerId,
    required this.oldDecoderName,
    required this.positionMs,
    required this.playWhenReady,
    required this.rate,
    required this.volume,
  });

  final EpisodeSource source;
  final int? oldPlayerId;
  final String oldDecoderName;
  final int positionMs;
  final bool playWhenReady;
  final double rate;
  final double volume;
  int? generation;
}

extension _PlayerPageRecovery on _PlayerPageState {
  bool _tryDecoderRecovery(Object error) {
    if (!isAndroidPlatform ||
        !_hasDisplayed ||
        _decoderRecoveryUsed ||
        error is! NativePlaybackException ||
        error.errorCode != 4003 ||
        !error.isVideoDecoderError ||
        PlaybackIssue.fromError(error) != PlaybackIssue.decoding) {
      return false;
    }
    final source = _currentSource;
    final decoder = error.videoDecoderName;
    final position = error.positionMs;
    final intent = error.playWhenReady;
    final rate = error.playbackRate;
    final volume = error.volume;
    if (source == null ||
        position == null ||
        position < 0 ||
        intent == null ||
        rate == null ||
        !rate.isFinite ||
        rate <= 0 ||
        volume == null ||
        !volume.isFinite ||
        volume < 0 ||
        volume > 1 ||
        decoder == null ||
        decoder.startsWith('OMX.google.') ||
        decoder.startsWith('c2.android.')) {
      AppLog.d(
        'player-decoder',
        'event=recovery_skipped reason=missing_snapshot_or_software playerId=${_player?.playerId} triggerCode=4003',
      );
      return false;
    }
    _decoderRecoveryUsed = true;
    final recovery = _DecoderRecovery(
      source: source,
      oldPlayerId: _player?.playerId,
      oldDecoderName: decoder,
      positionMs: position,
      playWhenReady: intent,
      rate: rate,
      volume: volume,
    );
    _logDecoderRecovery('triggered', recovery);
    // _loadVideo increments the generation and detaches the old instance
    // synchronously, before any native work or storage operation can finish.
    unawaited(_loadVideo(recovery: recovery, autoplay: intent));
    return true;
  }

  void _watchDecoderRecovery(NativePlayer player, int generation) {
    _decoderRecoveryTimer?.cancel();
    _decoderRecoveryTimer = Timer(const Duration(seconds: 15), () {
      if (_current(generation, player) && _decoderRecovery != null) {
        _fail(
          TimeoutException('Software decoder first frame timed out'),
          generation,
        );
      }
    });
  }

  void _finishDecoderRecovery(NativePlayer player, int generation) {
    final recovery = _decoderRecovery;
    if (recovery == null || recovery.generation != generation) return;
    _decoderRecoveryTimer?.cancel();
    _decoderRecovery = null;
    _logDecoderRecovery('succeeded', recovery);
    PlayerToast.show(
      context,
      recovery.playWhenReady ? '硬解异常，已切换软件解码继续播放' : '硬解异常，已切换软件解码，保持暂停',
    );
  }

  void _logDecoderRecovery(
    String outcome,
    _DecoderRecovery recovery, {
    Object? error,
  }) {
    AppLog.d(
      'player-decoder',
      jsonEncode({
        'phase': 'recovery',
        'outcome': outcome,
        'triggerCode': 4003,
        'target': 'software',
        'oldPlayerId': recovery.oldPlayerId,
        'oldDecoderName': recovery.oldDecoderName,
        'playerId': _player?.playerId,
        'videoDecoderName': _player?.decoderName,
        'positionMs': recovery.positionMs,
        'playWhenReady': recovery.playWhenReady,
        'playbackRate': recovery.rate,
        'volume': recovery.volume,
        'generation': recovery.generation,
        'nativeTimestampMs': DateTime.now().millisecondsSinceEpoch,
        if (error is NativePlaybackException) 'errorCode': error.errorCode,
        if (error is TimeoutException) 'reason': 'first_frame_timeout',
      }),
    );
  }
}
