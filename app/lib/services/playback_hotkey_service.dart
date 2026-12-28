import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';
import 'boss_key_preferences.dart';
import 'boss_key_service.dart';
import 'desktop_platform.dart';
import 'native_player.dart';
import 'playback_hotkey_preferences.dart';

/// A separate native registration. Recording suspends both desktop shortcuts.
class PlaybackHotkeyService {
  PlaybackHotkeyService._();

  static final instance = PlaybackHotkeyService._();
  final status = ValueNotifier(const BossKeyStatus());
  BossKeyNativeBridge _bridge = MethodChannelDesktopHotkeyBridge(
    playback: true,
  );
  bool Function() _platformSupported = () => isMediaDesktop;
  Future<void> Function() _togglePlayback = NativePlayer.toggleActivePlayback;
  DateTime Function() _clock = DateTime.now;
  DateTime? _lastTrigger;
  Future<void>? _queue;
  bool _initialized = false;
  int _recording = 0;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final previous = _queue;
    final completer = Completer<T>();
    Future<void> run() async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    }

    late final Future<void> tail;
    final next = previous == null ? run() : previous.then((_) => run());
    tail = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_queue, tail)) _queue = null;
    });
    _queue = tail;
    return completer.future;
  }

  Future<void> initialize() => _serialize(() async {
    if (!_platformSupported()) return;
    try {
      await _prepare();
      if (PlaybackHotkeyPreferences.instance.enabled.value) {
        final result = await _apply(enabled: true, persist: false);
        if (!result.ok) {
          status.value = status.value.copyWith(
            errorMessage: result.errorMessage,
          );
        }
      }
    } catch (error, stack) {
      AppLog.w('playback-hotkey', '初始化全局播放快捷键失败', error: error, stack: stack);
      status.value = status.value.copyWith(errorMessage: _describe(error));
    }
  });

  Future<void> _prepare() async {
    await PlaybackHotkeyPreferences.instance.load();
    await BossKeyPreferences.instance.load();
    if (_initialized) return;
    _bridge.setTriggerHandler(handleTriggered);
    final caps = await _bridge.capabilities();
    status.value = status.value.copyWith(
      globalHotkeySupported: caps.globalHotkey,
      backend: caps.backend,
    );
    _initialized = true;
  }

  Future<BossKeyApplyResult> setEnabled(bool enabled) =>
      _serialize(() => _apply(enabled: enabled));

  Future<BossKeyApplyResult> updateShortcut(BossKeyShortcut shortcut) =>
      _serialize(() => _apply(shortcut: shortcut));

  Future<BossKeyApplyResult> _apply({
    bool? enabled,
    BossKeyShortcut? shortcut,
    bool persist = true,
  }) async {
    if (!_platformSupported()) {
      return const BossKeyApplyResult.failure('当前平台不支持全局播放快捷键');
    }
    final prefs = PlaybackHotkeyPreferences.instance;
    final previous = status.value;
    try {
      await _prepare();
      final nextEnabled = enabled ?? prefs.enabled.value;
      final nextShortcut = shortcut ?? prefs.shortcut.value;
      final validation = nextShortcut.validationError;
      if (validation != null) return BossKeyApplyResult.failure(validation);
      if ((nextShortcut.key == 'F11' && !nextShortcut.hasAnyModifier) ||
          (nextShortcut.key == 'B' &&
              nextShortcut.ctrl &&
              !nextShortcut.alt &&
              !nextShortcut.shift &&
              !nextShortcut.meta)) {
        return const BossKeyApplyResult.failure('该快捷键已用于阅读器全屏或目录，请选择其他组合键');
      }
      if ((nextEnabled || shortcut != null) &&
          BossKeyPreferences.instance.enabled.value &&
          nextShortcut == BossKeyPreferences.instance.shortcut.value) {
        return const BossKeyApplyResult.failure('该快捷键已用于老板键，请选择其他组合键');
      }
      if (nextEnabled) {
        if (!status.value.globalHotkeySupported) {
          return const BossKeyApplyResult.failure(
            '当前桌面会话不支持全局快捷键；Wayland 请切换到 X11',
          );
        }
        await _bridge.register(nextShortcut);
        if (_recording > 0) await _bridge.unregister();
      } else {
        await _bridge.unregister();
      }
      if (persist) {
        final saved = shortcut != null
            ? await prefs.setShortcut(nextShortcut)
            : await prefs.setEnabled(nextEnabled);
        if (!saved) throw StateError('未能保存全局播放快捷键设置');
      }
      status.value = status.value.copyWith(
        registered: nextEnabled && _recording == 0,
        activeShortcut: nextEnabled && _recording == 0 ? nextShortcut : null,
        clearActiveShortcut: !nextEnabled || _recording > 0,
        clearErrorMessage: true,
      );
      return const BossKeyApplyResult.success();
    } catch (error, stack) {
      // Restoring the old registration also handles a preference-write failure.
      try {
        if (previous.registered && previous.activeShortcut != null) {
          await _bridge.register(previous.activeShortcut!);
        } else {
          await _bridge.unregister();
        }
        status.value = previous.copyWith(errorMessage: _describe(error));
      } catch (_) {
        status.value = previous.copyWith(
          registered: false,
          clearActiveShortcut: true,
          errorMessage: '恢复原快捷键失败，请重新启用全局播放快捷键',
        );
      }
      AppLog.w('playback-hotkey', '设置全局播放快捷键失败', error: error, stack: stack);
      return BossKeyApplyResult.failure(status.value.errorMessage);
    }
  }

  Future<void> beginRecording() => _serialize(() async {
    _recording++;
    if (_recording != 1 || !status.value.registered) return;
    await _bridge.unregister();
    status.value = status.value.copyWith(
      registered: false,
      clearActiveShortcut: true,
    );
  });

  Future<BossKeyApplyResult> endRecording() => _serialize(() async {
    if (_recording == 0) return const BossKeyApplyResult.success();
    _recording--;
    if (_recording > 0 || !PlaybackHotkeyPreferences.instance.enabled.value) {
      return const BossKeyApplyResult.success();
    }
    return _apply(enabled: true, persist: false);
  });

  Future<void> handleTriggered() async {
    if (!_platformSupported() ||
        _recording > 0 ||
        !status.value.registered ||
        !PlaybackHotkeyPreferences.instance.enabled.value) {
      return;
    }
    final now = _clock();
    if (_lastTrigger != null &&
        now.difference(_lastTrigger!) < const Duration(milliseconds: 300)) {
      return;
    }
    _lastTrigger = now;
    try {
      await _togglePlayback();
    } catch (error, stack) {
      AppLog.w('playback-hotkey', '切换播放状态失败', error: error, stack: stack);
    }
  }

  Future<void> shutdown() => _serialize(() async {
    _bridge.setTriggerHandler(null);
    if (_platformSupported() && _initialized) await _bridge.unregister();
    _initialized = false;
    _recording = 0;
    status.value = const BossKeyStatus();
  });

  String _describe(Object error) {
    if (error is MissingPluginException) return '当前桌面环境未接入全局快捷键通道';
    if (error is PlatformException) {
      if (error.code == 'HOTKEY_CONFLICT') return '该快捷键已被其他应用或老板键占用，请更换组合键';
      return error.message ?? '注册全局播放快捷键失败';
    }
    return '未能保存或注册全局播放快捷键，请重试';
  }

  @visibleForTesting
  void resetForTest({
    BossKeyNativeBridge? bridge,
    Future<void> Function()? togglePlayback,
    bool Function()? platformSupported,
    DateTime Function()? clock,
  }) {
    _bridge.setTriggerHandler(null);
    _bridge = bridge ?? MethodChannelDesktopHotkeyBridge(playback: true);
    _togglePlayback = togglePlayback ?? NativePlayer.toggleActivePlayback;
    _platformSupported = platformSupported ?? (() => isMediaDesktop);
    _clock = clock ?? DateTime.now;
    _lastTrigger = null;
    _initialized = false;
    _recording = 0;
    _queue = null;
    status.value = const BossKeyStatus();
  }
}
