import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_player.dart';

/// Owns one local AI recording independently of reader drawers.
class ReaderAiNarration extends ChangeNotifier {
  ReaderAiNarration._();
  static final instance = ReaderAiNarration._();
  static const _resumeKey = 'reader_ai_narration_v1';
  final _mediaOwner = NativePlayer.allocateRemoteOwner();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  NativePlayer? _player;
  Future<void>? _loading;
  Future<void> _operations = Future.value();
  Future<void> _writes = Future.value();
  Timer? _saveTimer;
  String? _path;
  String _title = '';
  String _bookId = '';
  String _chapterId = '';
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _busy = false;
  String? _error;

  String? get path => _path;
  String get title => _title;
  String get bookId => _bookId;
  String get chapterId => _chapterId;
  Duration get position => _player?.position ?? _position;
  Duration get duration => _player?.duration ?? _duration;
  bool get playing =>
      (_player?.playWhenReady ?? false) && !(_player?.completed ?? false);
  bool get busy => _busy;
  String? get error => _error;

  Future<void> load() =>
      _loading ??= _load().catchError((Object error, StackTrace stack) {
        _loading = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _load() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_resumeKey);
    if (raw == null) return;
    final Object? value;
    try {
      value = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (value is! Map || value['path'] is! String) return;
    final savedPath = value['path'] as String;
    if (!await File(savedPath).exists()) return;
    _path = savedPath;
    _title = value['title'] is String ? value['title'] as String : 'AI 朗读';
    _bookId = value['bookId'] is String ? value['bookId'] as String : '';
    _chapterId = value['chapterId'] is String
        ? value['chapterId'] as String
        : '';
    final ms = value['positionMs'];
    _position = Duration(
      milliseconds:
          value['completed'] != true && ms is num && ms.isFinite && ms >= 0
          ? ms.toInt()
          : 0,
    );
    notifyListeners();
  }

  Future<void> playRecording({
    required String path,
    required String title,
    required String bookId,
    required String chapterId,
  }) => _enqueue(() async {
    await load();
    if (!await File(path).exists()) throw StateError('已保存的语音文件不存在');
    _error = null;
    if (_path != path || _player == null) {
      final resume = _path == path ? _position : Duration.zero;
      await _releasePlayer();
      _path = path;
      _title = title;
      _bookId = bookId;
      _chapterId = chapterId;
      _position = resume;
      _duration = Duration.zero;
      final player = NativePlayer(audioOnly: true)..iosMediaOwner = _mediaOwner;
      _player = player;
      _registerRemote();
      player.setDesktopPlaybackHandler(this, toggle);
      void changed() {
        if (!identical(_player, player)) return;
        _position = player.position;
        _duration = player.duration;
        notifyListeners();
        _scheduleSave();
      }

      _subscriptions.addAll([
        player.positionStream.listen((_) => changed()),
        player.durationStream.listen((_) {
          changed();
          _syncForeground();
        }),
        player.playWhenReadyStream.listen((_) {
          changed();
          _syncForeground();
        }),
        player.completedStream.listen((completed) {
          changed();
          if (completed) {
            _syncForeground();
            unawaited(_save());
          }
        }),
        player.errorStream.listen((error) {
          if (!identical(_player, player)) return;
          _error = '音频播放失败：$error';
          notifyListeners();
        }),
      ]);
      try {
        await player.create(
          File(path).uri.toString(),
          '',
          startMs: resume.inMilliseconds,
        );
      } catch (_) {
        await _releasePlayer();
        rethrow;
      }
    }
    final player = _player!;
    _registerRemote();
    await NativePlayer.pauseOthers(player);
    if (player.completed) await player.seek(Duration.zero);
    await player.play();
    _syncForeground();
    await _save();
  });

  Future<void> resume() async {
    final savedPath = _path;
    if (savedPath == null) return;
    await playRecording(
      path: savedPath,
      title: _title,
      bookId: _bookId,
      chapterId: _chapterId,
    );
  }

  Future<void> pause() => _enqueue(() async {
    await _player?.pause();
    await _save();
    _syncForeground();
  });

  Future<void> toggle() => playing ? pause() : resume();

  Future<void> seek(Duration value) => _enqueue(() async {
    final player = _player;
    if (player == null || player.duration <= Duration.zero) return;
    final target = value.inMilliseconds.clamp(
      0,
      player.duration.inMilliseconds,
    );
    await player.seek(Duration(milliseconds: target));
    _position = player.position;
    _syncForeground(seeked: true);
    await _save();
  });

  Future<void> stop() => _enqueue(() async {
    await _releasePlayer();
    if (NativePlayer.ownsRemoteOwner(_mediaOwner)) {
      await NativePlayer.stopListenForeground(owner: _mediaOwner);
    }
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    _path = null;
    _title = '';
    _bookId = '';
    _chapterId = '';
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    await _save();
  });

  Future<void> _releasePlayer() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final player = _player;
    _player = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await player?.dispose();
  }

  void _registerRemote() {
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onAction: (action) {
        final operation = switch (action) {
          'play' || 'interruptionResume' => resume(),
          'pause' || 'interruptionPause' => pause(),
          'stop' => stop(),
          'playPause' => toggle(),
          _ => Future<void>.value(),
        };
        unawaited(operation.catchError((Object _) {}));
      },
      onSeek: (ms) =>
          unawaited(seek(Duration(milliseconds: ms)).catchError((Object _) {})),
      onBecomingNoisy: () => unawaited(pause().catchError((Object _) {})),
    );
    NativePlayer.claimRemoteOwner(_mediaOwner);
  }

  void _syncForeground({bool seeked = false}) {
    final player = _player;
    if (player == null ||
        !player.isCreated ||
        !NativePlayer.ownsRemoteOwner(_mediaOwner)) {
      return;
    }
    unawaited(
      NativePlayer.startListenForeground(
        owner: _mediaOwner,
        title: _title,
        episode: 'AI 朗读',
        chapterId: _chapterId,
        hasPrev: false,
        hasNext: false,
        playing: player.playWhenReady && !player.completed,
        positionMs: player.position.inMilliseconds,
        durationMs: player.duration.inMilliseconds,
        linuxPlayerId: player.playerId,
        seeked: seeked,
      ).catchError((Object error) {
        _error = '播放通知更新失败：$error';
        notifyListeners();
      }),
    );
  }

  void _scheduleSave() {
    _saveTimer ??= Timer(const Duration(seconds: 2), () {
      _saveTimer = null;
      unawaited(_save());
    });
  }

  Future<void> _save() {
    _position = position;
    final snapshot = _path == null
        ? null
        : jsonEncode({
            'path': _path,
            'title': _title,
            'bookId': _bookId,
            'chapterId': _chapterId,
            'positionMs': _position.inMilliseconds,
            'completed': _player?.completed ?? false,
          });
    final next = _writes
        .then((_) async {
          final sp = await SharedPreferences.getInstance();
          final ok = snapshot == null
              ? await sp.remove(_resumeKey)
              : await sp.setString(_resumeKey, snapshot);
          if (!ok) throw StateError('AI 朗读进度保存失败');
        })
        .catchError((Object error) {
          _error = '朗读进度保存失败：$error';
          notifyListeners();
        });
    _writes = next;
    return next;
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _operations.catchError((Object _) {}).then((_) async {
      _busy = true;
      notifyListeners();
      try {
        await operation();
      } catch (error) {
        _error = '音频操作失败：$error';
        rethrow;
      } finally {
        _busy = false;
        notifyListeners();
      }
    });
    _operations = next;
    return next;
  }
}
