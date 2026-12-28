import 'package:screen_retriever/screen_retriever.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../widgets/desktop_login.dart';
import 'desktop_media.dart';
import 'desktop_window_geometry.dart';
import 'app_log.dart';
import 'platform_channel.dart';
import 'platform_capabilities.dart';
import 'linux_platform.dart';
import 'windows_audio_diagnostics.dart';

export 'desktop_window_geometry.dart' show DesktopMiniWindowMode;

bool get isMediaDesktop =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        isMacOSDesktop);

bool get isMacOSDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

bool get isAndroidPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get isWindowsDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// iOS 与桌面共用进程内的 media_kit 播放器、Dart 侧文件通路与
/// [DesktopPlatform] 的通道契约。
///
/// 判定放在这里、而不是 `ios_platform.dart`:`ios_platform.dart` 需要 import
/// 本文件里的 [DesktopPlatform],反向再 import 会绕成一对循环依赖。
bool get isIOSPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// 打开文件时的类型筛选。
///
/// `file_selector` 的 iOS 实现只认 `uniformTypeIdentifiers`:只给 `extensions`
/// 的组会直接抛 `ArgumentError`(见 file_selector_ios 的
/// `_allowedUtiListFromTypeGroups`),UIDocumentPicker 不会退回去看扩展名。
/// 于是同一处入口按平台给两种表达,而不是在 iOS 上留一个必崩的路径。
XTypeGroup _openTypeGroup({
  required String label,
  required List<String> extensions,
  required List<String> iosTypes,
}) => isIOSPlatform
    ? XTypeGroup(label: label, uniformTypeIdentifiers: iosTypes)
    : XTypeGroup(label: label, extensions: extensions);

/// On Windows an inactive window is still visible; it simply lacks input focus.
/// Only hidden/paused/detached windows should defer foreground video playback.
bool playbackAppIsActive(AppLifecycleState? state) =>
    !(isLinuxDesktop && DesktopSystemSession.instance.blocked) &&
    (state == null ||
        state == AppLifecycleState.resumed ||
        (isMediaDesktop &&
            (state == AppLifecycleState.inactive ||
                (DesktopPlatform.bossKeyKeepsPlayback &&
                    (state == AppLifecycleState.hidden ||
                        state == AppLifecycleState.paused)))));

/// 桌面窗口只是失焦时，是否仍算「在前台」。
///
/// Flutter 3.13 起桌面端有真正的生命周期：窗口失去焦点报 `inactive`，
/// 最小化报 `hidden` / `paused`。**失焦不是退到后台** —— 窗口还在、渲染还在
/// 跑；把它当后台会让听书跟随停止翻页（鼠标点一下别的窗口，页面就不跟了）。
///
/// 与 [playbackAppIsActive] 是同一件事的两处用法：那个管视频前台播放，这个
/// 管阅读页的跟随与高亮。平台范围比它宽一点，三个桌面平台都成立。
bool desktopInactiveStillVisible(AppLifecycleState state) =>
    !(isLinuxDesktop && DesktopSystemSession.instance.blocked) &&
    (state == AppLifecycleState.resumed ||
        ((!kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.windows ||
                    defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.linux)) &&
            state == AppLifecycleState.inactive));

/// logind hints are observable, but compositor lock reliability is unverified.
class DesktopSystemSession extends ChangeNotifier {
  static final instance = DesktopSystemSession();
  bool locked = false;
  bool suspended = false;
  bool serviceAvailable = false;
  bool get blocked => locked || suspended;
  void accept(dynamic event) {
    if (event is! Map || event['value'] is! bool) return;
    final value = event['value'] as bool;
    switch (event['type']) {
      case 'locked':
        if (locked == value) return;
        locked = value;
      case 'suspend':
        if (suspended == value) return;
        suspended = value;
      case 'service':
        serviceAvailable = value;
        if (!value) AppLog.w('session', 'logind 不可用，无法保证锁屏/挂起通知');
      default:
        return;
    }
    notifyListeners();
  }

  AppLifecycleState get lifecycle => blocked
      ? AppLifecycleState.hidden
      : WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
}

class DesktopPlatform with WindowListener {
  DesktopPlatform._();
  static final instance = DesktopPlatform._();

  /// Set by the boss key before hiding, cleared after restoring. Explicit
  /// "continue playback" applies even when ordinary background audio is off.
  static bool bossKeyKeepsPlayback = false;
  static final navigatorKey = GlobalKey<NavigatorState>();
  static final readerBrightness = ValueNotifier<double>(1);
  static final fullscreen = ValueNotifier<bool>(false);
  static final maximized = ValueNotifier<bool>(false);
  static final miniWindowMode = ValueNotifier<DesktopMiniWindowMode>(
    DesktopMiniWindowMode.none,
  );
  static final alwaysOnTop = ValueNotifier<bool>(false);
  static bool get isMiniWindow =>
      miniWindowMode.value != DesktopMiniWindowMode.none;
  static const _boundsSaveDebounce = Duration(milliseconds: 350);
  final _events = <String, StreamController<dynamic>>{};
  final _players = <int, _DesktopPlayer>{};
  late final _tts = FlutterTts();
  SMTCWindows? _smtc;
  String? _utterance;
  int _nextId = 1000000;
  bool _closing = false;
  bool _windowInitialized = false;
  bool _windowBoundsReady = false;
  bool _applyingWindowTransition = false;
  Timer? _boundsSaveTimer;
  SavedWindowBounds? _lastNormalBounds;
  bool _restoreMaximizedAfterMini = false;
  Rect? _miniInitialBounds;
  bool _miniBoundsTouched = false;
  Future<void>? _windowTransitionQueue;
  Future<void> Function()? beforeClose;
  Future<void> _awakeQueue = Future.value();
  bool _readerAwake = false;
  bool _playerAwake = false;
  String? _readerSession;
  Timer? _readerTimer;

  Stream<dynamic> events(String name) =>
      (_events[name] ??= StreamController<dynamic>.broadcast()).stream;
  void _emit(String name, dynamic event) => _events[name]?.add(event);

  Future<void> initialize() async {
    if (!isWindowsDesktop && !isMacOSDesktop) return;
    MediaKit.ensureInitialized();
    PlatformChannels.invoke = invoke;
    PlatformChannels.events = events;
    if (supportsSystemTts) initializeSpeech();
    if (isMacOSDesktop) {
      // The native runner shows its window even if a window-management plugin
      // call stalls. Keep that optional setup off the first-frame path.
      unawaited(
        _initializeWindow().catchError((Object error, StackTrace stack) {
          AppLog.w('startup', 'macOS 窗口设置失败', error: error, stack: stack);
        }),
      );
      return;
    }
    await _initializeWindow();
    await _initializeWindowsMediaControls();
  }

  Future<({Rect primary, List<Rect> all})> _queryDisplayWorkAreas() async {
    const fallback = Rect.fromLTWH(0, 0, 1280, 800);
    Rect primary = fallback;
    try {
      primary = desktopDisplayWorkArea(
        await screenRetriever.getPrimaryDisplay(),
      );
    } catch (_) {}
    final all = <Rect>[];
    try {
      final displays = await screenRetriever.getAllDisplays();
      for (final display in displays) {
        all.add(desktopDisplayWorkArea(display));
      }
    } catch (_) {}
    if (all.isEmpty) all.add(primary);
    return (primary: primary, all: all);
  }

  Future<void> _initializeWindow() async {
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    final displays = await _queryDisplayWorkAreas();
    final minSize = normalDesktopMinSize(displays.primary);
    final defaultSize = normalDesktopDefaultSize(displays.primary);
    final saved = await DesktopWindowBoundsStore.instance.loadNormal().timeout(
      const Duration(milliseconds: 300),
      onTimeout: () => null,
    );
    final resolved = resolveRestoredWindowBounds(
      saved: saved,
      workAreas: displays.all,
      primaryWorkArea: displays.primary,
      defaultSize: defaultSize,
      minSize: minSize,
    );
    _applyingWindowTransition = true;
    final shown = Completer<void>();
    try {
      await windowManager.waitUntilReadyToShow(
        WindowOptions(
          size: resolved.size,
          minimumSize: minSize,
          center: resolved.position == null,
          title: '什锦铺',
          titleBarStyle: isMacOSDesktop
              ? TitleBarStyle.normal
              : TitleBarStyle.hidden,
        ),
        () {
          unawaited(() async {
            try {
              if (resolved.rect != null) {
                try {
                  await windowManager.setBounds(resolved.rect);
                } catch (_) {}
              }
              await windowManager.show();
              await windowManager.focus();
              if (resolved.maximized) {
                try {
                  await windowManager.maximize();
                } catch (_) {}
                // Re-affirm maximized state after the first Flutter frame in
                // case the native runner's first-frame show raced with zoom.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  unawaited(() async {
                    if (isMiniWindow || fullscreen.value) return;
                    try {
                      if (!await windowManager.isMaximized()) {
                        await windowManager.maximize();
                      }
                      maximized.value = await windowManager.isMaximized();
                    } catch (_) {}
                  }());
                });
              }
              try {
                maximized.value = await windowManager.isMaximized();
              } catch (_) {}
              if (resolved.rect != null) {
                _lastNormalBounds = SavedWindowBounds.fromRect(
                  resolved.rect!,
                  maximized: maximized.value,
                );
              } else if (!maximized.value) {
                final captured = await _safeGetBounds();
                if (captured != null) {
                  final candidate = SavedWindowBounds.fromRect(captured);
                  if (candidate.isValid) _lastNormalBounds = candidate;
                }
              }
              _windowInitialized = true;
              _windowBoundsReady = true;
            } finally {
              _applyingWindowTransition = false;
              if (!shown.isCompleted) shown.complete();
            }
          }());
        },
      );
      await shown.future;
    } catch (_) {
      _applyingWindowTransition = false;
      rethrow;
    }
  }

  Future<void> _initializeWindowsMediaControls() async {
    // Optional system media integration must not prevent reading or startup.
    try {
      await SMTCWindows.initialize();
      _smtc = SMTCWindows();
      _smtc!.buttonPressStream.listen((button) {
        final action = switch (button) {
          PressedButton.play => 'playPause',
          PressedButton.pause => 'playPause',
          PressedButton.next => 'next',
          PressedButton.previous => 'prev',
          PressedButton.stop => 'stop',
          _ => null,
        };
        if (action != null) {
          unawaited(
            PlatformChannels.notify(
              'fqapp/native_player',
              'onNotificationAction',
              {'action': action},
            ),
          );
        }
      });
      await _smtc!.disableSmtc();
    } catch (_) {
      _smtc = null;
    }
  }

  Future<void> disposeMedia() async {
    final hosts = _players.values.toList();
    _players.clear();
    for (final host in hosts) {
      await host.dispose();
    }
  }

  /// 装配系统朗读的完成/错误回调。
  ///
  /// 回调把 flutter_tts 的完成/失败翻成 `fqapp/system_tts_events` 的 `done` /
  /// `error`,与 Android 原生实现是同一份契约。
  void initializeSpeech() {
    if (!supportsSystemTts) return;
    _tts.setCompletionHandler(() {
      final id = _utterance;
      if (id != null) {
        _utterance = null;
        _emit('fqapp/system_tts_events', {'type': 'done', 'id': id});
      }
    });
    _tts.setErrorHandler((dynamic _) {
      final id = _utterance;
      _utterance = null;
      _emit('fqapp/system_tts_events', {'type': 'error', 'id': id});
    });
  }

  void diagnoseWindowsAudio(int? id, double slider) {
    _players[id]?.audioDiagnostics?.schedule('manual', slider: slider);
  }

  Widget videoSurface(int id, {Key? key}) {
    final host = _players[id];
    return host == null
        ? const SizedBox.expand()
        : Video(
            key: key,
            controller: host.video,
            controls: NoVideoControls,
            fit: BoxFit.fill,
            // media_kit's own Windows wakelock overwrites thread execution
            // flags outside the reader/player vote. Keep one Windows owner.
            wakelock: !isWindowsDesktop,
            pauseUponEnteringBackgroundMode: false,
            resumeUponEnteringForegroundMode: false,
          );
  }

  Future<T> _runWindowTransition<T>(Future<T> Function() action) {
    final previous = _windowTransitionQueue;
    final completer = Completer<T>();
    Future<void> run() async {
      _applyingWindowTransition = true;
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      } finally {
        _applyingWindowTransition = false;
      }
    }

    late final Future<void> tail;
    final next = previous == null ? run() : previous.then((_) => run());
    tail = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_windowTransitionQueue, tail)) {
        _windowTransitionQueue = null;
      }
    });
    _windowTransitionQueue = tail;
    return completer.future;
  }

  Future<Rect?> _safeGetBounds() async {
    try {
      return await windowManager.getBounds();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _safeIsMaximized() async {
    try {
      return await windowManager.isMaximized();
    } catch (_) {
      return maximized.value;
    }
  }

  Future<bool> _safeIsMinimized() async {
    try {
      return await windowManager.isMinimized();
    } catch (_) {
      return false;
    }
  }

  Future<bool> _safeIsVisible() async {
    try {
      return await windowManager.isVisible();
    } catch (_) {
      return true;
    }
  }

  Future<bool> _safeIsFullScreen() async {
    try {
      return await windowManager.isFullScreen();
    } catch (_) {
      return fullscreen.value;
    }
  }

  bool _miniRectChanged(Rect current) {
    final initial = _miniInitialBounds;
    if (initial == null) return true;
    return (current.left - initial.left).abs() > 2 ||
        (current.top - initial.top).abs() > 2 ||
        (current.width - initial.width).abs() > 2 ||
        (current.height - initial.height).abs() > 2;
  }

  void _scheduleSaveWindowBounds() {
    if (!_windowBoundsReady || _applyingWindowTransition) return;
    _boundsSaveTimer?.cancel();
    _boundsSaveTimer = Timer(_boundsSaveDebounce, () {
      unawaited(_captureAndSaveWindowBounds());
    });
  }

  Future<void> _captureAndSaveWindowBounds() async {
    if (!_windowBoundsReady || _applyingWindowTransition) return;
    if (!await _safeIsVisible()) return;
    if (await _safeIsMinimized()) return;
    if (fullscreen.value || await _safeIsFullScreen()) return;

    final currentMaximized = await _safeIsMaximized();
    final activeMini = miniWindowMode.value;
    if (activeMini != DesktopMiniWindowMode.none) {
      if (currentMaximized) return;
      final bounds = await _safeGetBounds();
      if (bounds == null) return;
      final candidate = SavedWindowBounds.fromRect(bounds);
      if (!candidate.isValid) return;
      if (_miniBoundsTouched || _miniRectChanged(bounds)) {
        _miniBoundsTouched = true;
        await DesktopWindowBoundsStore.instance.saveMini(activeMini, candidate);
      }
      return;
    }

    if (currentMaximized) {
      final base = _lastNormalBounds;
      if (base != null && base.isValid) {
        final updated = base.copyWith(maximized: true);
        _lastNormalBounds = updated;
        await DesktopWindowBoundsStore.instance.saveNormal(updated);
      }
      return;
    }

    final bounds = await _safeGetBounds();
    if (bounds == null) return;
    final candidate = SavedWindowBounds.fromRect(bounds, maximized: false);
    if (!candidate.isValid) return;
    _lastNormalBounds = candidate;
    await DesktopWindowBoundsStore.instance.saveNormal(candidate);
  }

  Future<void> setFullscreen(bool value) => _runWindowTransition(() async {
    if (value && isMiniWindow) {
      await _exitMiniWindowInternal(restoreBounds: false);
    }
    try {
      await windowManager.setFullScreen(value);
    } catch (_) {}
    fullscreen.value = value;
    if (!value) {
      try {
        maximized.value = await windowManager.isMaximized();
      } catch (_) {}
    }
  });

  /// Shrinks the single desktop window into an always-on-top compact mini
  /// window without tearing down playback or reading state.
  Future<void> enterMiniWindow(
    DesktopMiniWindowMode mode, {
    double? aspectRatio,
  }) => _runWindowTransition(() async {
    if (mode == DesktopMiniWindowMode.none) {
      await _exitMiniWindowInternal(restoreBounds: true);
      return;
    }
    if (!isMediaDesktop) return;
    if (miniWindowMode.value == mode) return;

    _boundsSaveTimer?.cancel();

    if (fullscreen.value) {
      try {
        await windowManager.setFullScreen(false);
      } catch (_) {}
      fullscreen.value = false;
    }

    final previousMini = miniWindowMode.value;
    if (previousMini == DesktopMiniWindowMode.none) {
      final wasMaximized = await _safeIsMaximized();
      _restoreMaximizedAfterMini = wasMaximized;
      if (!wasMaximized) {
        final currentBounds = await _safeGetBounds();
        if (currentBounds != null) {
          final normal = SavedWindowBounds.fromRect(
            currentBounds,
            maximized: false,
          );
          if (normal.isValid) {
            _lastNormalBounds = normal;
            await DesktopWindowBoundsStore.instance.saveNormal(normal);
          }
        }
      } else {
        try {
          await windowManager.unmaximize();
        } catch (_) {}
        maximized.value = false;
      }
    } else {
      await _saveCurrentMiniBoundsIfNeeded(previousMini);
    }

    final displays = await _queryDisplayWorkAreas();
    final savedMini = await DesktopWindowBoundsStore.instance.loadMini(mode);
    final targetRect = resolveMiniWindowBounds(
      mode: mode,
      saved: savedMini,
      workAreas: displays.all,
      primaryWorkArea: displays.primary,
      anchorWindowBounds: _lastNormalBounds?.rect,
      aspectRatio: aspectRatio,
    );
    final minSize = miniDesktopMinSize(mode, displays.primary);

    // Lower minimumSize before shrinking, and apply always-on-top AFTER
    // setBounds because Windows SetBounds uses SetWindowPos(HWND_TOP).
    try {
      await windowManager.setMinimumSize(minSize);
    } catch (_) {}
    try {
      await windowManager.setBounds(targetRect);
    } catch (_) {}
    try {
      await windowManager.setAlwaysOnTop(true);
    } catch (_) {}

    _miniInitialBounds = targetRect;
    _miniBoundsTouched = savedMini != null;
    alwaysOnTop.value = true;
    miniWindowMode.value = mode;
  });

  /// Restores the normal desktop window size, position, and always-on-top state.
  Future<void> exitMiniWindow() =>
      _runWindowTransition(() => _exitMiniWindowInternal(restoreBounds: true));

  Future<void> toggleMiniWindow(
    DesktopMiniWindowMode mode, {
    double? aspectRatio,
  }) => miniWindowMode.value == mode
      ? exitMiniWindow()
      : enterMiniWindow(mode, aspectRatio: aspectRatio);

  Future<void> _saveCurrentMiniBoundsIfNeeded(
    DesktopMiniWindowMode mode,
  ) async {
    if (mode == DesktopMiniWindowMode.none) return;
    final currentBounds = await _safeGetBounds();
    if (currentBounds == null) return;
    final candidate = SavedWindowBounds.fromRect(currentBounds);
    if (!candidate.isValid) return;
    if (_miniBoundsTouched || _miniRectChanged(currentBounds)) {
      _miniBoundsTouched = true;
      await DesktopWindowBoundsStore.instance.saveMini(mode, candidate);
    }
  }

  Future<void> _exitMiniWindowInternal({required bool restoreBounds}) async {
    final activeMode = miniWindowMode.value;
    if (activeMode == DesktopMiniWindowMode.none) return;

    _boundsSaveTimer?.cancel();
    await _saveCurrentMiniBoundsIfNeeded(activeMode);

    try {
      await windowManager.setAlwaysOnTop(false);
    } catch (_) {}
    alwaysOnTop.value = false;

    final displays = await _queryDisplayWorkAreas();
    final minSize = normalDesktopMinSize(displays.primary);
    try {
      await windowManager.setMinimumSize(minSize);
    } catch (_) {}

    if (restoreBounds) {
      final savedNormal =
          _lastNormalBounds ??
          await DesktopWindowBoundsStore.instance.loadNormal();
      final resolved = resolveRestoredWindowBounds(
        saved: savedNormal?.copyWith(maximized: false),
        workAreas: displays.all,
        primaryWorkArea: displays.primary,
        defaultSize: normalDesktopDefaultSize(displays.primary),
        minSize: minSize,
      );
      try {
        if (resolved.rect != null) {
          await windowManager.setBounds(resolved.rect);
        } else {
          await windowManager.setSize(resolved.size);
          await windowManager.center();
        }
      } catch (_) {}

      final shouldMaximize = _restoreMaximizedAfterMini;
      _restoreMaximizedAfterMini = false;
      if (shouldMaximize) {
        try {
          await windowManager.maximize();
          maximized.value = true;
        } catch (_) {}
      } else {
        try {
          maximized.value = await windowManager.isMaximized();
        } catch (_) {}
      }
    } else {
      _restoreMaximizedAfterMini = false;
    }

    _miniInitialBounds = null;
    _miniBoundsTouched = false;
    miniWindowMode.value = DesktopMiniWindowMode.none;
  }

  Future<void> setAlwaysOnTop(bool value) async {
    if (!isMediaDesktop) return;
    try {
      await windowManager.setAlwaysOnTop(value);
    } catch (_) {}
    alwaysOnTop.value = value;
  }

  Future<void> toggleAlwaysOnTop() => setAlwaysOnTop(!alwaysOnTop.value);

  Future<void> minimizeWindow() async {
    if (!isWindowsDesktop) return;
    try {
      await windowManager.minimize();
    } catch (_) {}
  }

  Future<void> toggleMaximizeWindow() async {
    if (!isWindowsDesktop) return;
    if (isMiniWindow) {
      await exitMiniWindow();
      return;
    }
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  Future<void> closeWindow() async {
    if (!isWindowsDesktop) return;
    try {
      await windowManager.close();
    } catch (_) {}
  }

  Future<void> startWindowDragging() async {
    if (!isMediaDesktop) return;
    try {
      await windowManager.startDragging();
    } catch (_) {}
  }

  @override
  void onWindowResize() {
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowResized() {
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowMove() {
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowMoved() {
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowMaximize() {
    maximized.value = true;
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowUnmaximize() {
    maximized.value = false;
    _scheduleSaveWindowBounds();
  }

  @override
  void onWindowLeaveFullScreen() {
    fullscreen.value = false;
  }

  @override
  void onWindowEnterFullScreen() {
    fullscreen.value = true;
  }

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    _boundsSaveTimer?.cancel();
    try {
      if (_windowInitialized) {
        try {
          await _captureAndSaveWindowBounds();
        } catch (_) {}
      }
      try {
        await beforeClose?.call();
      } catch (_) {}
      for (final host in _players.values.toList()) {
        await host.dispose();
      }
      _players.clear();
      _utterance = null;
      if (supportsSystemTts) await _tts.stop();
      await _smtc?.disableSmtc();
      _readerTimer?.cancel();
      await _setAwake(reader: false, player: false);
    } finally {
      await windowManager.destroy();
    }
  }

  @visibleForTesting
  Future<void> initializeWindowForTest() => _initializeWindow();

  @visibleForTesting
  Future<void> flushWindowBoundsForTest() => _captureAndSaveWindowBounds();

  @visibleForTesting
  void resetWindowStateForTest() {
    _boundsSaveTimer?.cancel();
    _boundsSaveTimer = null;
    _closing = false;
    _windowInitialized = false;
    _windowBoundsReady = false;
    _applyingWindowTransition = false;
    _lastNormalBounds = null;
    _restoreMaximizedAfterMini = false;
    _miniInitialBounds = null;
    _miniBoundsTouched = false;
    _windowTransitionQueue = null;
    fullscreen.value = false;
    maximized.value = false;
    miniWindowMode.value = DesktopMiniWindowMode.none;
    alwaysOnTop.value = false;
  }

  Future<dynamic> invoke(
    String channel,
    String method,
    dynamic arguments,
  ) async {
    final args = arguments is Map ? arguments : const <dynamic, dynamic>{};
    switch (channel) {
      case 'fqapp/native_player':
        if (method == 'create') {
          MediaKit.ensureInitialized();
          final id = _nextId++;
          final host = _DesktopPlayer(
            id,
            (event) => _emit('fqapp/native_player/events', event),
          );
          _players[id] = host;
          unawaited(
            host.open(
              args['cdnUrl'] as String,
              args['keyHex'] as String,
              startPositionMs: args['startPositionMs'],
            ),
          );
          return {'playerId': id};
        }
        if (method == 'reopen') {
          // 后台切章不能新建 mpv（音频输出初始化会挂住），改为复用同一个
          // 播放器原地换源；完成时发 `reopened` 事件，由 Dart 侧等待。
          final rawId = args['id'];
          final host = rawId is num ? _players[rawId.toInt()] : null;
          if (host == null) {
            throw StateError('Player is unavailable for reopen');
          }
          unawaited(
            host.reopen(
              args['cdnUrl'] as String,
              args['keyHex'] as String,
              args['requestId'] as int,
            ),
          );
          return null;
        }
        if (method == 'setKeepScreenOn') {
          AppLog.d('player-awake', 'desktop channel arrived on=${args['on']}');
          await _setAwake(player: args['on'] == true);
          return null;
        }
        if (method == 'startListenForeground') {
          final smtc = _smtc;
          if (smtc == null) return null;
          await smtc.updateMetadata(
            MusicMetadata(
              title: args['title'] as String?,
              artist: args['episode'] as String?,
              // Windows 的「正在播放」卡片同样用作品封面（issue #123）；
              // SMTC 自己按 URL 拉图，取不到就保留应用图标。
              thumbnail: switch (args['coverUrl']) {
                final String url when url.isNotEmpty => url,
                _ => null,
              },
            ),
          );
          await smtc.setIsPrevEnabled(args['hasPrev'] == true);
          await smtc.setIsNextEnabled(args['hasNext'] == true);
          await smtc.updateTimeline(
            PlaybackTimeline(
              startTimeMs: 0,
              endTimeMs: (args['durationMs'] as num?)?.toInt() ?? 0,
              positionMs: (args['positionMs'] as num?)?.toInt() ?? 0,
              minSeekTimeMs: 0,
              maxSeekTimeMs: (args['durationMs'] as num?)?.toInt() ?? 0,
            ),
          );
          await smtc.setPlaybackStatus(
            args['playing'] == true
                ? PlaybackStatus.playing
                : PlaybackStatus.paused,
          );
          await smtc.enableSmtc();
          return null;
        }
        if (method == 'stopListenForeground') {
          await _smtc?.disableSmtc();
          return null;
        }
        if (isLinuxDesktop &&
            !const {
              'dispose',
              'play',
              'pause',
              'seek',
              'setRate',
              'setVolume',
              'getPlaybackSettings',
            }.contains(method)) {
          throw PlatformException(
            code: 'unsupported_platform',
            message: method,
          );
        }
        final id = (args['id'] as num?)?.toInt();
        final host = _players[id];
        if (method == 'dispose') {
          _players.remove(id);
          await host?.dispose();
          return null;
        }
        if (host == null) {
          throw PlatformException(code: 'player_closed', message: '播放器已关闭');
        }
        if (method == 'getPlaybackSettings') {
          return {
            'volume': host.player.state.volume / 100,
            'rate': host.player.state.rate,
          };
        }
        await host.command(method, args);
        return null;
      case 'fqapp/library_backup':
        return _backup(method, args);
      case 'fqapp/local_books':
        if (method == 'pickBookFile') return pickBook();
        if (method == 'pickBookFiles') return pickBookFiles();
        if (method == 'pickBookFolder') return pickBookFolder();
        if (method == 'readPickedBook') {
          return readPickedBook(args['token']?.toString() ?? '');
        }
        if (method == 'releasePickedBooks') {
          _pickedBooks.clear();
          return null;
        }
      case 'fqapp/downloads':
        if (method == 'getDefaultExportDirectory') {
          if (isIOSPlatform || isMacOSDesktop) return null;
          return (await getDownloadsDirectory())?.path;
        }
        if (method == 'pickExportDirectory') {
          if (isIOSPlatform) return null;
          final picked = await getDirectoryPath(confirmButtonText: '选择导出目录');
          if (picked == null || picked.trim().isEmpty) return null;
          final normalized = picked.trim();
          return {'uri': normalized, 'displayPath': normalized};
        }
        if (method == 'releaseExportDirectory') {
          return null;
        }
        if (method == 'openFile') {
          if (isIOSPlatform) {
            throw PlatformException(
              code: 'unsupported_platform',
              message: '当前平台不支持直接打开本地文件',
            );
          }
          final targetPath = ((args['path'] ?? args['uri']) as String?)?.trim();
          if (targetPath == null || targetPath.isEmpty) {
            throw PlatformException(
              code: 'invalid_argument',
              message: '文件路径为空',
            );
          }
          await _openLocalFile(targetPath);
          return true;
        }
        if (method == 'saveText') {
          final fileName = args['fileName'] as String;
          final rawBytes = args['bytes'];
          final bytes = rawBytes is Uint8List
              ? rawBytes
              : Uint8List.fromList(utf8.encode(args['text'] as String));
          final directoryUri = (args['directoryUri'] as String?)?.trim();
          final saveToDirectory = args['saveToDirectory'] == true;
          final extensions = [
            switch (fileName.split('.').last.toLowerCase()) {
              'json' => 'json',
              'md' => 'md',
              _ => 'txt',
            },
          ];
          final useDirectDir =
              !isIOSPlatform &&
              ((directoryUri != null && directoryUri.isNotEmpty) ||
                  saveToDirectory);
          final String? path;
          if (useDirectDir) {
            path = await _saveToDirectory(
              fileName,
              bytes,
              directoryPath: directoryUri,
              fallbackExtensions: extensions,
            );
          } else {
            path = await _save(fileName, bytes, extensions);
          }
          if (path == null) {
            throw PlatformException(code: 'cancelled', message: '已取消保存');
          }
          // iOS 的分享面板写的是应用私有临时目录,不能报成「下载目录」。
          return {
            'path': path,
            if (useDirectDir) 'uri': path,
            'public': !isIOSPlatform,
          };
        }
        if (method == 'saveBytes') {
          final fileName = args['fileName'];
          final rawBytes = args['bytes'];
          if (fileName is! String ||
              fileName.trim().isEmpty ||
              rawBytes is! Uint8List ||
              rawBytes.isEmpty) {
            throw PlatformException(
              code: 'invalid_argument',
              message: '导出文件名或内容无效',
            );
          }
          final extension = fileName.split('.').last.toLowerCase();
          if (extension != 'epub') {
            throw PlatformException(
              code: 'invalid_argument',
              message: '仅允许保存 EPUB 文件',
            );
          }
          final directoryUri = (args['directoryUri'] as String?)?.trim();
          final saveToDirectory = args['saveToDirectory'] == true;
          final useDirectDir =
              !isIOSPlatform &&
              ((directoryUri != null && directoryUri.isNotEmpty) ||
                  saveToDirectory);
          final String? path;
          if (useDirectDir) {
            path = await _saveToDirectory(
              fileName,
              rawBytes,
              directoryPath: directoryUri,
              fallbackExtensions: const ['epub'],
            );
          } else {
            path = await _save(fileName, rawBytes, const ['epub']);
          }
          if (path == null) {
            throw PlatformException(code: 'cancelled', message: '已取消保存');
          }
          return {
            'path': path,
            if (useDirectDir) 'uri': path,
            'public': !isIOSPlatform,
          };
        }
        if (method == 'saveImage') {
          final fileName = args['fileName'] as String;
          final rawBytes = args['bytes'];
          if (rawBytes is! Uint8List || rawBytes.isEmpty) {
            throw PlatformException(
              code: 'invalid_argument',
              message: '图片内容为空',
            );
          }
          final ext = switch (fileName.split('.').last.toLowerCase()) {
            'png' => 'png',
            'gif' => 'gif',
            'webp' => 'webp',
            'heic' || 'heif' => 'heic',
            'avif' => 'avif',
            'bmp' => 'bmp',
            _ => 'jpg',
          };
          final path = await _save(fileName, rawBytes, [ext]);
          if (path == null) {
            throw PlatformException(code: 'cancelled', message: '已取消保存');
          }
          return {'path': path, 'public': !isIOSPlatform};
        }
      case 'fqapp/reader':
        return _reader(method, args);
      case 'fqapp/system_tts':
        return _speech(method, args);
      case 'fqapp/fanqie_account':
        if (isMacOSDesktop &&
            const {'login', 'cancelLogin', 'clearSession'}.contains(method)) {
          return const MethodChannel('fqapp/macos').invokeMethod(method);
        }
        if (method == 'login') {
          final context = navigatorKey.currentContext;
          if (context == null) {
            throw PlatformException(code: 'not_ready', message: '窗口尚未就绪');
          }
          return DesktopLogin.open(context);
        }
        if (method == 'cancelLogin') {
          DesktopLogin.cancel();
          return null;
        }
        if (method == 'clearSession') {
          await DesktopLogin.clearSession();
          return null;
        }
      case 'fqapp/eink-refresh':
        return false;
      case 'fqapp/volume-key':
        return null;
      case 'fqapp/fair_memory':
        return null;
    }
    throw MissingPluginException('$channel/$method');
  }

  Future<dynamic> _speech(String method, Map args) async {
    requireSystemTtsSupport();
    switch (method) {
      case 'engines':
        final voices = await _tts.getVoices;
        // 默认项不是真实音色:选中它时 initialize 退回 setLanguage('zh-CN'),
        // 由系统挑一个默认中文语音。
        return {
          'defaultEngine': 'windows',
          'engines': [
            {'package': 'windows', 'label': 'Windows 默认语音'},
            if (voices is List)
              for (final voice in voices)
                if (voice is Map && voice['name'] is String)
                  {
                    'package': jsonEncode({
                      'name': voice['name'],
                      'locale': voice['locale'],
                    }),
                    'label': '${voice['name']} (${voice['locale']})',
                  },
          ],
        };
      case 'voices':
        final voices = await _tts.getVoices;
        return [
          if (voices is List)
            for (final voice in voices)
              if (voice is Map && voice['name'] is String)
                {
                  'name': jsonEncode({
                    'name': voice['name'],
                    'locale': voice['locale']?.toString() ?? '',
                  }),
                  'locale': voice['locale']?.toString() ?? '',
                  'label': '${voice['name']} (${voice['locale'] ?? ''})',
                  'network': false,
                  'quality': 300,
                },
        ];
      case 'initialize':
        await _tts.stop();
        _utterance = null;
        final voiceArg = args['voice'];
        final engine = args['engine'];
        if (voiceArg is String && voiceArg.startsWith('{')) {
          final voice = (jsonDecode(voiceArg) as Map).cast<String, String>();
          await _tts.setVoice(voice);
        } else if (engine is String && engine.startsWith('{')) {
          final voice = (jsonDecode(engine) as Map).cast<String, String>();
          await _tts.setVoice(voice);
        } else {
          await _tts.setLanguage('zh-CN');
        }
        final rate = ((args['rate'] as num?)?.toDouble() ?? 1).clamp(0.5, 3.0);
        await _tts.setSpeechRate((rate * 0.5).clamp(0.1, 1.0).toDouble());
        final pitch = ((args['pitch'] as num?)?.toDouble() ?? 1).clamp(
          0.5,
          2.0,
        );
        await _tts.setPitch(pitch.toDouble());
        return 300;
      case 'setRate':
        final rate = ((args['rate'] as num?)?.toDouble() ?? 1).clamp(0.5, 3.0);
        await _tts.setSpeechRate((rate * 0.5).clamp(0.1, 1.0).toDouble());
        return null;
      case 'setPitch':
        final pitch = ((args['pitch'] as num?)?.toDouble() ?? 1).clamp(
          0.5,
          2.0,
        );
        await _tts.setPitch(pitch.toDouble());
        return null;
      case 'setVoice':
        final voiceArg = args['voice'];
        if (voiceArg is String && voiceArg.startsWith('{')) {
          final voice = (jsonDecode(voiceArg) as Map).cast<String, String>();
          await _tts.setVoice(voice);
        } else {
          await _tts.setLanguage('zh-CN');
        }
        return null;
      case 'preview':
        await _tts.stop();
        final voiceArg = args['voice'];
        if (voiceArg is String && voiceArg.startsWith('{')) {
          final voice = (jsonDecode(voiceArg) as Map).cast<String, String>();
          await _tts.setVoice(voice);
        } else {
          await _tts.setLanguage('zh-CN');
        }
        final rate = ((args['rate'] as num?)?.toDouble() ?? 1).clamp(0.5, 3.0);
        await _tts.setSpeechRate((rate * 0.5).clamp(0.1, 1.0).toDouble());
        final pitch = ((args['pitch'] as num?)?.toDouble() ?? 1).clamp(
          0.5,
          2.0,
        );
        await _tts.setPitch(pitch.toDouble());
        final text = (args['text'] as String?)?.trim().isNotEmpty == true
            ? args['text'] as String
            : '这是一段系统朗读试听，当前语速与音调已生效。';
        await _tts.speak(text);
        return null;
      case 'speak':
        _utterance = args['id'] as String;
        final result = await _tts.speak(args['text'] as String);
        if (result == 0) {
          throw PlatformException(
            code: 'tts_failed',
            message: 'Windows 语音不可用，请安装中文语音',
          );
        }
        return null;
      case 'setVolume':
        // flutter_tts expects 0.0-1.0; the media slider already sends 0..1.
        await _tts.setVolume(
          ((args['volume'] as num?)?.toDouble() ?? 1)
              .clamp(0.0, 1.0)
              .toDouble(),
        );
        return null;
      case 'pause':
        // Android's native pause stops the engine but keeps audio focus. The
        // shared flutter_tts path has no separate pause, so stopping the
        // current utterance and clearing it is equivalent; the session/focus
        // stays put until stopListenForeground releases it (AudioSessionBridge).
        _utterance = null;
        await _tts.stop();
        return null;
      case 'stop':
      case 'shutdown':
        _utterance = null;
        await _tts.stop();
        return null;
      case 'settings':
        if (isMacOSDesktop) {
          await Process.run('open', [
            'x-apple.systempreferences:com.apple.Accessibility-Settings.extension',
          ]);
        } else {
          await Process.run('explorer.exe', ['ms-settings:speech']);
        }
        return null;
    }
    throw MissingPluginException(method);
  }

  Future<dynamic> _reader(String method, Map args) async {
    if (isLinuxDesktop &&
        (method == 'setImmersive' || method == 'setBrightness')) {
      throw PlatformException(
        code: 'unsupported_platform',
        message: 'Linux does not provide this Android device control',
      );
    }
    switch (method) {
      case 'start':
        _readerSession = args['session'] as String?;
        _readerTimer?.cancel();
        _readerTimer = Timer.periodic(
          const Duration(minutes: 1),
          (_) => _emit('fqapp/reader/events', _readerStatus()),
        );
        if (!isLinuxDesktop) _setBrightness(args['brightness']);
        return _readerStatus();
      case 'setBrightness':
        _setBrightness(args['brightness']);
        return true;
      case 'keepScreenOn':
        await _setAwake(reader: args['on'] == true);
        return null;
      case 'stop':
      case 'suspend':
        _readerTimer?.cancel();
        readerBrightness.value = 1;
        await _setAwake(reader: false);
        return null;
      case 'setImmersive':
        return null;
      case 'pickFont':
        final file = await openFile(
          acceptedTypeGroups: [
            _openTypeGroup(
              label: '字体',
              extensions: ['ttf', 'otf', 'ttc'],
              iosTypes: ['public.font'],
            ),
          ],
        );
        if (file == null) return null;
        if (await file.length() > 32 * 1024 * 1024) {
          throw PlatformException(code: 'file_size', message: '字体不能超过 32 MB');
        }
        final root = await getApplicationSupportDirectory();
        final fonts = await Directory(
          '${root.path}/fonts',
        ).create(recursive: true);
        final target = File(
          '${fonts.path}/${DateTime.now().microsecondsSinceEpoch}-${_safeName(file.name)}',
        );
        await File(file.path).copy(target.path);
        return {'path': target.path, 'name': file.name};
      case 'pickImage':
        final file = await openFile(
          acceptedTypeGroups: [
            _openTypeGroup(
              label: '阅读背景图片',
              extensions: ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
              iosTypes: ['public.image'],
            ),
          ],
        );
        if (file == null) return null;
        return {'path': file.path, 'name': file.name};
    }
    if (isLinuxDesktop) {
      throw PlatformException(code: 'unsupported_platform', message: method);
    }
    return null;
  }

  void _setBrightness(dynamic raw) {
    final value = raw is num ? raw.toDouble() : -1.0;
    readerBrightness.value = value < 0 ? 1 : value.clamp(.05, 1);
  }

  Map<String, dynamic> _readerStatus() => {
    'session': _readerSession,
    'timestamp': DateTime.now().millisecondsSinceEpoch,
    if (!isLinuxDesktop) 'systemBrightness': 1.0,
  };
  Future<void> _setAwake({bool? reader, bool? player}) {
    final request = _awakeQueue.then((_) async {
      final oldReader = _readerAwake, oldPlayer = _playerAwake;
      _readerAwake = reader ?? oldReader;
      _playerAwake = player ?? oldPlayer;
      AppLog.d(
        'player-awake',
        'votes reader=$oldReader->$_readerAwake player=$oldPlayer->$_playerAwake',
      );
      try {
        await _updateAwake();
      } catch (error, stack) {
        _readerAwake = oldReader;
        _playerAwake = oldPlayer;
        AppLog.w(
          'player-awake',
          'apply failed; votes rolled back reader=$oldReader player=$oldPlayer',
          error: error,
          stack: stack,
        );
        rethrow;
      }
    });
    _awakeQueue = request.catchError((Object _) {});
    return request;
  }

  Future<void> _updateAwake() async {
    if (isLinuxDesktop) {
      await const MethodChannel('fqapp/desktop_session').invokeMethod<void>(
        'setKeepScreenOn',
        {'on': _readerAwake || _playerAwake},
      );
      return;
    }
    if (isIOSPlatform || isMacOSDesktop) {
      // iOS / macOS 只有一个进程级亮屏开关,reader/player 两份投票已经在 _setAwake
      // 里合成为一个值:某一方撤回自己的票,不能让另一方的常亮跟着一起没。
      if (_readerAwake || _playerAwake) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
      return;
    }
    if (isWindowsDesktop) {
      // Thread execution state belongs to an OS thread, not a Dart isolate.
      // The runner applies and clears it on its persistent platform thread.
      final result = await const MethodChannel('fqapp/windows_awake')
          .invokeMapMethod<String, dynamic>('setKeepScreenOn', {
            'on': _readerAwake || _playerAwake,
          })
          .timeout(const Duration(seconds: 3));
      AppLog.i(
        'player-awake',
        'SetThreadExecutionState thread=${result?['threadId']} '
            'owner=${result?['ownerThreadId']} flags=${result?['flags']} '
            'result=${result?['previousState']} error=${result?['error']}',
      );
      if (result == null ||
          result['previousState'] == 0 ||
          result['previousState'] is! int ||
          result['threadId'] is! int ||
          result['ownerThreadId'] is! int ||
          result['threadId'] != result['ownerThreadId']) {
        throw PlatformException(
          code: 'WINDOWS_AWAKE_FAILED',
          message: 'Windows rejected the keep-screen-on request',
          details: result,
        );
      }
      return;
    }
  }

  static final _windowsReservedStem = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$',
    caseSensitive: false,
  );

  String _safeName(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'[.\s]+$'), '')
        .trim();
    if (cleaned.isEmpty) return '';
    final dot = cleaned.indexOf('.');
    final stem = dot >= 0 ? cleaned.substring(0, dot) : cleaned;
    if (_windowsReservedStem.hasMatch(stem)) {
      return '_$cleaned';
    }
    return cleaned;
  }

  Future<String?> _saveToDirectory(
    String name,
    Uint8List bytes, {
    String? directoryPath,
    required List<String> fallbackExtensions,
  }) async {
    final trimmedDir = directoryPath?.trim();
    // On sandboxed macOS, getDownloadsDirectory() resolves inside the app's
    // private container rather than ~/Downloads; use native Save As instead.
    if (isMacOSDesktop && (trimmedDir == null || trimmedDir.isEmpty)) {
      return _save(name, bytes, fallbackExtensions);
    }
    String? resolvedDir = (trimmedDir != null && trimmedDir.isNotEmpty)
        ? trimmedDir
        : (await getDownloadsDirectory())?.path;
    if (resolvedDir == null || resolvedDir.isEmpty) {
      return _save(name, bytes, fallbackExtensions);
    }
    try {
      final dir = Directory(resolvedDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final safeName = _safeName(name);
      final target = _uniqueFileInDirectory(
        dir,
        safeName.isEmpty ? 'book.txt' : safeName,
      );
      await target.writeAsBytes(bytes, flush: true);
      return target.path;
    } on FileSystemException catch (error) {
      if (isMacOSDesktop) {
        return _save(name, bytes, fallbackExtensions);
      }
      throw PlatformException(
        code: 'directory_unavailable',
        message: '无法写入导出目录：${error.message}',
      );
    }
  }

  File _uniqueFileInDirectory(Directory dir, String fileName) {
    var candidate = File(p.join(dir.path, fileName));
    bool occupied(File file) =>
        FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (!occupied(candidate)) return candidate;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    var index = 1;
    while (occupied(candidate)) {
      candidate = File(p.join(dir.path, '${stem}_$index$ext'));
      index++;
    }
    return candidate;
  }

  Future<void> _openLocalFile(String targetPath) async {
    if (Platform.isWindows) {
      _openWindowsFile(targetPath);
      return;
    }
    final String executable;
    if (Platform.isMacOS) {
      executable = 'open';
    } else if (Platform.isLinux) {
      executable = 'xdg-open';
    } else {
      throw PlatformException(
        code: 'unsupported_platform',
        message: '当前平台不支持直接打开本地文件',
      );
    }
    final ProcessResult result;
    try {
      result = await Process.run(executable, [targetPath]);
    } on ProcessException catch (error) {
      throw PlatformException(
        code: 'no_app',
        message: '系统缺少文件打开工具（$executable）：${error.message}',
      );
    }
    if (result.exitCode != 0) {
      final stderrText = (result.stderr ?? '').toString().trim();
      final noApp =
          (Platform.isLinux && result.exitCode == 3) ||
          stderrText.toLowerCase().contains('no application knows how to open');
      throw PlatformException(
        code: noApp ? 'no_app' : 'open_failed',
        message: noApp
            ? '系统未安装可打开此类型文件的应用'
            : (stderrText.isNotEmpty
                  ? '无法打开导出文件：$stderrText'
                  : '无法打开导出文件（退出码 ${result.exitCode}）'),
      );
    }
  }

  void _openWindowsFile(String targetPath) {
    final shell32 = DynamicLibrary.open('shell32.dll');
    final shellExecute = shell32
        .lookupFunction<
          IntPtr Function(
            IntPtr hwnd,
            Pointer<Utf16> lpOperation,
            Pointer<Utf16> lpFile,
            Pointer<Utf16> lpParameters,
            Pointer<Utf16> lpDirectory,
            Int32 nShowCmd,
          ),
          int Function(
            int hwnd,
            Pointer<Utf16> lpOperation,
            Pointer<Utf16> lpFile,
            Pointer<Utf16> lpParameters,
            Pointer<Utf16> lpDirectory,
            int nShowCmd,
          )
        >('ShellExecuteW');
    final verb = 'open'.toNativeUtf16();
    final file = targetPath.toNativeUtf16();
    try {
      // SW_SHOWNORMAL = 1; values <= 32 indicate an error (31 = SE_ERR_NOASSOC).
      final code = shellExecute(0, verb, file, nullptr, nullptr, 1);
      if (code <= 32) {
        if (code == 31) {
          throw PlatformException(code: 'no_app', message: '系统未安装可打开此类型文件的应用');
        }
        throw PlatformException(
          code: 'open_failed',
          message: '无法打开导出文件（错误码 $code）',
        );
      }
    } finally {
      calloc.free(verb);
      calloc.free(file);
    }
  }

  Future<String?> _save(
    String name,
    Uint8List bytes,
    List<String> extensions,
  ) async {
    // iOS 没有「另存为」面板(file_selector_ios 没实现 getSaveLocation),
    // 改成写临时文件再弹系统分享面板,由用户决定存到「文件」、发出去还是
    // 取消。返回的是分享文件在**应用私有临时目录**里的路径,调用方不能把
    // 它当成「下载目录」。
    if (isIOSPlatform) {
      return const MethodChannel('fqapp/ios_files').invokeMethod<String>(
        'saveFile',
        {'name': _safeName(name), 'bytes': bytes},
      );
    }
    final location = await getSaveLocation(
      suggestedName: _safeName(name),
      acceptedTypeGroups: [XTypeGroup(label: '文件', extensions: extensions)],
    );
    if (location == null) return null;
    if (isLinuxDesktop) {
      if (!await _saveLinux(location.path, bytes)) return null;
    } else {
      await XFile.fromData(bytes, name: name).saveTo(location.path);
    }
    return location.path;
  }

  Future<bool> _saveLinux(String path, Uint8List bytes) async {
    final libc = DynamicLibrary.process();
    final open = libc
        .lookupFunction<
          Int32 Function(Pointer<Utf8>, Int32, Uint32),
          int Function(Pointer<Utf8>, int, int)
        >('open');
    final close = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'close',
    );
    final errno = libc
        .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
          '__errno_location',
        );
    // Linux open flags: write-only, no symlink following, nonblocking, close-on-exec.
    const flags = 0x1 | 0x20000 | 0x800 | 0x80000;
    final nativePath = path.toNativeUtf8();
    int fd;
    var existing = false;
    try {
      fd = open(
        nativePath,
        flags | 0x40 | 0x80,
        0x1b6,
      ); // O_CREAT | O_EXCL, 0666
      if (fd < 0 && errno().value == 17) {
        // EEXIST
        existing = true;
        fd = open(nativePath, flags, 0);
      }
      if (fd < 0) {
        throw FileSystemException('无法打开保存文件', path, OSError('', errno().value));
      }
    } finally {
      malloc.free(nativePath);
    }
    try {
      // Pin the opened inode: a replaced path must never redirect this write.
      final file = File('/proc/self/fd/$fd');
      final before = await file.stat();
      if (before.type != FileSystemEntityType.file) {
        throw FileSystemException('只能保存到普通文件', path);
      }
      if (existing) {
        final context = navigatorKey.currentContext;
        if (context == null || !context.mounted) {
          throw PlatformException(code: 'not_ready', message: '窗口尚未就绪');
        }
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('覆盖已有文件？'),
            content: Text('文件已存在，覆盖后无法撤销：\n$path'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('覆盖'),
              ),
            ],
          ),
        );
        if (confirmed != true) return false;
      }
      final after = await file.stat();
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          await Link(file.path).target() !=
              await File(path).resolveSymbolicLinks() ||
          before.size != after.size ||
          before.modified != after.modified ||
          before.changed != after.changed ||
          before.mode != after.mode) {
        throw PlatformException(
          code: 'file_changed',
          message: '目标文件已变化，请重新选择保存位置',
        );
      }
      await file.writeAsBytes(bytes, flush: true);
      if (await Link(file.path).target() !=
          await File(path).resolveSymbolicLinks()) {
        throw PlatformException(code: 'file_changed', message: '保存期间目标文件已被替换');
      }
      return true;
    } finally {
      close(fd);
    }
  }

  Future<Directory> _captureDirectory() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/fanqie_capture').create(recursive: true);
  }

  bool _validPart(String name) =>
      RegExp(r'^part-[0-9]+-[a-fA-F0-9-]+\.json$').hasMatch(name);
  Future<dynamic> _backup(String method, Map args) async {
    switch (method) {
      case 'saveBackup':
        return await _save(args['name'] as String, args['bytes'] as Uint8List, [
              'json',
            ]) !=
            null;
      case 'openBackup':
        final selected = await openFile(
          acceptedTypeGroups: [
            _openTypeGroup(
              label: '备份文件',
              extensions: ['json'],
              iosTypes: ['public.json'],
            ),
          ],
        );
        if (selected == null) return null;
        final requestedLimit = args['maxBytes'];
        final limit = requestedLimit is int
            ? requestedLimit.clamp(1, 128 * 1024 * 1024)
            : 128 * 1024 * 1024;
        if (await selected.length() > limit) {
          throw PlatformException(code: 'file_size', message: '备份文件过大');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in selected.openRead()) {
          if (bytes.length + chunk.length > limit) {
            throw PlatformException(code: 'file_size', message: '备份文件过大');
          }
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      case 'storeFanqieCapture':
        final root = await _captureDirectory();
        final temp = File('${root.path}/latest.tmp');
        await temp.writeAsBytes(args['bytes'] as Uint8List, flush: true);
        await temp.rename('${root.path}/latest.json');
        return true;
      case 'latestFanqieCapture':
        final root = await _captureDirectory();
        final file = File('${root.path}/latest.json');
        return await file.exists() ? file.readAsBytes() : null;
      case 'storeFanqieCapturePart':
        final root = await _captureDirectory();
        final random = Random.secure();
        final suffix = List.generate(
          12,
          (_) => random.nextInt(16).toRadixString(16),
        ).join();
        final name =
            'part-${DateTime.now().microsecondsSinceEpoch}-$suffix.json';
        await File(
          '${root.path}/$name',
        ).writeAsBytes(args['bytes'] as Uint8List, flush: true);
        return name;
      case 'readFanqieCapturePart':
        final name = args['name'] as String;
        if (!_validPart(name)) {
          throw PlatformException(code: 'invalid_part', message: '分卷名称无效');
        }
        final root = await _captureDirectory();
        final file = File('${root.path}/$name');
        return await file.exists() ? file.readAsBytes() : null;
      case 'exportFanqieCapture':
        final root = await _captureDirectory();
        final archive = Archive();
        final bytes = args['bytes'] as Uint8List;
        archive.addFile(ArchiveFile('capture.json', bytes.length, bytes));
        for (final name in (args['parts'] as List).cast<String>().toSet()) {
          if (!_validPart(name)) throw PlatformException(code: 'invalid_part');
          final bytes = await File('${root.path}/$name').readAsBytes();
          archive.addFile(ArchiveFile(name, bytes.length, bytes));
        }
        return await _save(
              args['name'] as String,
              Uint8List.fromList(ZipEncoder().encode(archive)),
              ['zip'],
            ) !=
            null;
    }
    throw MissingPluginException(method);
  }

  final Map<String, ({XFile? xfile, File? file, String name})> _pickedBooks =
      {};
  int _pickedTokenCounter = 0;

  Future<Map<String, dynamic>?> pickBook() async {
    final file = await openFile(
      acceptedTypeGroups: [
        _openTypeGroup(
          label: '本地书籍',
          extensions: ['txt', 'epub', 'pdf', 'mobi', 'azw3'],
          iosTypes: [
            'public.plain-text',
            'org.idpf.epub-container',
            'com.adobe.pdf',
            'com.amazon.mobipocket-ebook',
            'com.amazon.azw3-ebook',
          ],
        ),
      ],
    );
    if (file == null) return null;
    return _readPickedXFile(file);
  }

  Future<List<Map<String, dynamic>>?> pickBookFiles() async {
    final files = await openFiles(
      acceptedTypeGroups: [
        _openTypeGroup(
          label: '本地书籍',
          extensions: ['txt', 'epub', 'pdf', 'mobi', 'azw3'],
          iosTypes: [
            'public.plain-text',
            'org.idpf.epub-container',
            'com.adobe.pdf',
            'com.amazon.mobipocket-ebook',
            'com.amazon.azw3-ebook',
          ],
        ),
      ],
    );
    if (files.isEmpty) return null;
    _pickedBooks.clear();
    final out = <Map<String, dynamic>>[];
    for (final file in files.take(500)) {
      final token = 'desk_${++_pickedTokenCounter}_${file.name.hashCode}';
      _pickedBooks[token] = (xfile: file, file: null, name: file.name);
      int size = -1;
      try {
        size = await file.length();
      } catch (_) {}
      out.add({
        'token': token,
        'name': file.name,
        'relativePath': file.name,
        'size': size,
      });
    }
    return out;
  }

  Future<Map<String, dynamic>?> pickBookFolder() async {
    final dirPath = await getDirectoryPath(confirmButtonText: '选择书籍文件夹');
    if (dirPath == null || dirPath.isEmpty) return null;
    final root = Directory(dirPath);
    if (!await root.exists()) return null;
    _pickedBooks.clear();
    final files = <Map<String, dynamic>>[];
    var truncated = false;
    final queue = <({Directory dir, String prefix, int depth})>[
      (dir: root, prefix: '', depth: 0),
    ];
    while (queue.isNotEmpty && !truncated) {
      final current = queue.removeAt(0);
      try {
        await for (final entity in current.dir.list(
          recursive: false,
          followLinks: false,
        )) {
          final segments = entity.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .toList();
          final name = segments.isEmpty ? '' : segments.last;
          if (name.isEmpty || name.startsWith('.')) continue;
          final rel = current.prefix.isEmpty ? name : '${current.prefix}/$name';
          if (entity is Directory) {
            if (current.depth < 10) {
              queue.add((dir: entity, prefix: rel, depth: current.depth + 1));
            }
          } else if (entity is File) {
            final lower = name.toLowerCase();
            if (!lower.endsWith('.txt') &&
                !lower.endsWith('.epub') &&
                !lower.endsWith('.pdf') &&
                !lower.endsWith('.mobi') &&
                !lower.endsWith('.azw3')) {
              continue;
            }
            if (files.length >= 500) {
              truncated = true;
              break;
            }
            int size = -1;
            try {
              size = await entity.length();
            } catch (_) {}
            final token = 'desk_${++_pickedTokenCounter}_${rel.hashCode}';
            _pickedBooks[token] = (xfile: null, file: entity, name: name);
            files.add({
              'token': token,
              'name': name,
              'relativePath': rel,
              'size': size,
            });
          }
        }
      } catch (_) {}
    }
    files.sort(
      (a, b) => (a['relativePath'] as String).toLowerCase().compareTo(
        (b['relativePath'] as String).toLowerCase(),
      ),
    );
    final rootName = root.uri.pathSegments
        .where((s) => s.isNotEmpty)
        .lastOrNull;
    return {
      'folderName': rootName ?? dirPath,
      'truncated': truncated,
      'files': files,
    };
  }

  Future<Map<String, dynamic>> readPickedBook(String token) async {
    final entry = _pickedBooks[token];
    if (entry == null) {
      throw PlatformException(code: 'INVALID_TOKEN', message: '文件授权已过期，请重新选择');
    }
    if (entry.xfile != null) {
      return _readPickedXFile(entry.xfile!);
    }
    final file = entry.file!;
    final length = await file.length();
    if (length > 32 * 1024 * 1024) {
      throw PlatformException(code: 'file_size', message: '书籍不能超过 32 MB');
    }
    final bytes = await file.readAsBytes();
    return {'name': entry.name, 'bytes': bytes, 'byteLength': bytes.length};
  }

  Future<Map<String, dynamic>> _readPickedXFile(XFile file) async {
    if (await file.length() > 32 * 1024 * 1024) {
      throw PlatformException(code: 'file_size', message: '书籍不能超过 32 MB');
    }
    final bytes = await file.readAsBytes();
    return {'name': file.name, 'bytes': bytes, 'byteLength': bytes.length};
  }
}

/// Decode the already size-checked bytes; never re-read a mutable picked file.
Future<String> decodeLinuxText(Uint8List bytes) async {
  if (bytes.length >= 2 &&
      ((bytes[0] == 255 && bytes[1] == 254) ||
          (bytes[0] == 254 && bytes[1] == 255))) {
    return decodeDesktopText(bytes);
  }
  try {
    return utf8.decode(bytes).replaceFirst(RegExp('^\uFEFF'), '');
  } on FormatException {
    final process = await Process.start('iconv', [
      '-f',
      'GB18030',
      '-t',
      'UTF-8',
    ]);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.drain<void>();
    process.stdin.add(bytes);
    await process.stdin.close();
    final text = await output;
    await errors;
    if (await process.exitCode != 0) throw const FormatException('无法解码本地书籍');
    return text;
  }
}

String decodeDesktopText(Uint8List bytes) {
  if (bytes.length >= 2 &&
      ((bytes[0] == 255 && bytes[1] == 254) ||
          (bytes[0] == 254 && bytes[1] == 255))) {
    final little = bytes[0] == 255;
    return String.fromCharCodes([
      for (var i = 2; i + 1 < bytes.length; i += 2)
        little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
    ]);
  }
  try {
    return utf8.decode(bytes).replaceFirst(RegExp('^\uFEFF'), '');
  } on FormatException {
    // 中文 TXT 大量是 GBK/GB18030。Windows 上有系统转换 API,其余平台只能
    // 走系统 libiconv —— 早先这里无条件 `DynamicLibrary.open('kernel32.dll')`,
    // 在 iOS/macOS 上必然打不开,导入 GB18030 的 TXT 只剩一句失败的提示。
    return Platform.isWindows
        ? _decodeGb18030Windows(bytes)
        : _decodeGb18030Iconv(bytes);
  }
}

/// GB18030 → UTF-16,走 Windows 的 `MultiByteToWideChar`(代码页 54936)。
///
/// flags=0 表示宽松转换:遇到非法字节用 U+FFFD 顶替,而不是整段失败。
String _decodeGb18030Windows(Uint8List bytes) {
  final convert = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Int32 Function(
          Uint32,
          Uint32,
          Pointer<Uint8>,
          Int32,
          Pointer<Uint16>,
          Int32,
        ),
        int Function(int, int, Pointer<Uint8>, int, Pointer<Uint16>, int)
      >('MultiByteToWideChar');
  final input = calloc<Uint8>(bytes.length);
  input.asTypedList(bytes.length).setAll(0, bytes);
  Pointer<Uint16> output = nullptr;
  try {
    final length = convert(54936, 0, input, bytes.length, nullptr, 0);
    if (length == 0) throw const FormatException('无法识别 TXT 编码');
    output = calloc<Uint16>(length);
    if (convert(54936, 0, input, bytes.length, output, length) == 0) {
      throw const FormatException('无法读取 TXT');
    }
    return String.fromCharCodes(output.asTypedList(length));
  } finally {
    calloc.free(input);
    if (output != nullptr) calloc.free(output);
  }
}

typedef _IconvOpenNative = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _IconvOpenDart = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _IconvNative =
    IntPtr Function(
      Pointer<Void>,
      Pointer<Pointer<Uint8>>,
      Pointer<IntPtr>,
      Pointer<Pointer<Uint8>>,
      Pointer<IntPtr>,
    );
typedef _IconvDart =
    int Function(
      Pointer<Void>,
      Pointer<Pointer<Uint8>>,
      Pointer<IntPtr>,
      Pointer<Pointer<Uint8>>,
      Pointer<IntPtr>,
    );
typedef _IconvCloseNative = Int32 Function(Pointer<Void>);
typedef _IconvCloseDart = int Function(Pointer<Void>);
typedef _ErrnoNative = Pointer<Int32> Function();
typedef _ErrnoDart = Pointer<Int32> Function();

/// `iconv_open` 失败时返回 `(iconv_t)-1`,也就是整字全是 1 的指针。
///
/// Dart 把这个字读成有符号整数,所以哨兵只等于 -1:拿 `>= 0` 之类的判断会
/// 把失败当成成功,然后把这个假描述符交给 `iconv`。
const _iconvInvalid = -1;

/// 输出缓冲单轮大小。写满时 `iconv` 报 E2BIG,续下一轮。
const _iconvChunk = 1 << 16;

/// libc 里 errno 的访问器各平台不同名:Apple 是 `__error`,glibc/musl 是
/// `__errno_location`,bionic 是 `__errno`。
Pointer<Int32> Function() _errnoAccessor(DynamicLibrary libc) {
  for (final name in const ['__error', '__errno_location', '__errno']) {
    try {
      return libc.lookupFunction<_ErrnoNative, _ErrnoDart>(name);
    } on ArgumentError {
      continue;
    }
  }
  throw const FormatException('无法识别 TXT 编码');
}

/// GB18030 → UTF-8,走系统 libiconv。
///
/// iOS/macOS 的 libiconv 在 libSystem 里、随进程一起加载,所以能从
/// `DynamicLibrary.process()` 的全局符号里查到(iOS 不允许像桌面那样
/// dlopen 系统库;`-liconv` 只负责让链接器认这个库)。
String _decodeGb18030Iconv(Uint8List bytes) {
  final libc = DynamicLibrary.process();
  final open = libc.lookupFunction<_IconvOpenNative, _IconvOpenDart>(
    'iconv_open',
  );
  final convert = libc.lookupFunction<_IconvNative, _IconvDart>('iconv');
  final close = libc.lookupFunction<_IconvCloseNative, _IconvCloseDart>(
    'iconv_close',
  );
  final errno = _errnoAccessor(libc);
  // E2BIG:输出缓冲不够。POSIX 里各平台一致是 7。
  const e2big = 7;
  final target = 'UTF-8'.toNativeUtf8();
  Pointer<Void> descriptor = nullptr;
  try {
    // 各平台库里的编码名不完全一致:GB18030 覆盖 GBK/CP936,缺了再退一级。
    for (final name in const ['GB18030', 'GBK', 'CP936']) {
      final source = name.toNativeUtf8();
      try {
        descriptor = open(target, source);
      } finally {
        // iconv_open 自己复制编码名,这里可以立刻释放。
        calloc.free(source);
      }
      if (descriptor != nullptr && descriptor.address != _iconvInvalid) break;
    }
  } finally {
    calloc.free(target);
  }
  if (descriptor == nullptr || descriptor.address == _iconvInvalid) {
    throw const FormatException('无法识别 TXT 编码');
  }
  final input = calloc<Uint8>(bytes.length);
  input.asTypedList(bytes.length).setAll(0, bytes);
  final inPtr = calloc<Pointer<Uint8>>()..value = input;
  final inLeft = calloc<IntPtr>()..value = bytes.length;
  final outBuf = calloc<Uint8>(_iconvChunk);
  final outPtr = calloc<Pointer<Uint8>>();
  final outLeft = calloc<IntPtr>();
  // 输出缓冲每轮复用,而 [BytesBuilder] 默认会复制 add 进来的那一段,所以
  // 下一轮覆盖 outBuf 不会动到已经收下的字节。
  final builder = BytesBuilder();
  try {
    while (inLeft.value > 0) {
      outPtr.value = outBuf;
      outLeft.value = _iconvChunk;
      final result = convert(descriptor, inPtr, inLeft, outPtr, outLeft);
      final produced = _iconvChunk - outLeft.value;
      if (produced > 0) builder.add(outBuf.asTypedList(produced));
      // 成功:iconv 只有在吃完所有输入时才不返回 -1。
      if (result != -1) break;
      // 失败必须看 errno:只有 E2BIG(输出写满)才续下一轮。EILSEQ/EINVAL
      // 说明这段字节不是 GB18030,已经产出的半截文本不能当成导入成功。
      if (errno().value == e2big && produced > 0) continue;
      throw const FormatException('无法识别 TXT 编码');
    }
  } finally {
    close(descriptor);
    calloc.free(input);
    calloc.free(inPtr);
    calloc.free(inLeft);
    calloc.free(outBuf);
    calloc.free(outPtr);
    calloc.free(outLeft);
  }
  return utf8.decode(builder.takeBytes());
}

/// `create` 下发的续播起点（`startPositionMs`，> 0 才有）落到 media_kit 的
/// [Media.start] 上。
///
/// media_kit 在 mpv 的 on_load 钩子里把它设成 `start` 属性，即 prepare 前生效，
/// 与 Android 端约定一致；Dart 侧 `NativePlayer` 也已按起点显示进度和弹幕锚点。
/// 加密流走本地 CENC 代理，起点处的读取是普通的 `Range: bytes=N-` 请求，
/// 与拖动进度条走同一条路。
@visibleForTesting
Media desktopPlaybackMedia(String uri, Object? startPositionMs) {
  final startMs = startPositionMs is num ? startPositionMs.toInt() : 0;
  return Media(
    uri,
    start: startMs > 0 ? Duration(milliseconds: startMs) : null,
  );
}

/// 为刚建好的 media_kit [VideoController] 请求一帧。
///
/// `VideoController` 构造时用 `addPostFrameCallback` 推迟纹理创建，
/// `Player.open` 又会等 `VideoController` 初始化完成；而 `addPostFrameCallback`
/// 本身不请求帧。窗口静止时（例如 Windows 短剧 feed 起播第一集，画面上只有
/// 一张静态封面），没有任何东西请求新帧，`open` 就一直挂着，直到鼠标划过
/// 窗口触发重绘，或 Dart 侧 25 秒的创建超时报「播放失败」。后续集数不受影响，
/// 因为正在播的视频会持续驱动帧。Windows 与 Linux 都会遇到。
@visibleForTesting
void requestVideoControllerFrame() => WidgetsBinding.instance.scheduleFrame();

/// 诊断构建开关：`--dart-define=FQAPP_PLAYER_DIAGNOSTICS=true` 时把 mpv 日志
/// 放宽到 info 级写进应用日志，用来排查「某些剧集播不了」。产品构建不开。
const desktopPlayerDiagnostics = bool.fromEnvironment(
  'FQAPP_PLAYER_DIAGNOSTICS',
);

/// mpv reports decoder and transport errors on the same stream. Only the
/// category crosses the player bridge, never the raw message or media URL.
Map<String, Object> desktopPlaybackFailure(
  String message, {
  String? videoDecoderLog,
}) {
  final text = message.toLowerCase();
  final videoDecoder =
      isWindowsDesktop &&
      ((message == videoDecoderLog && text.contains('decoder')) ||
          text.contains('failed to initialize a video decoder') ||
          text.contains('could not open codec for video') ||
          text.contains('video decoder init failed') ||
          text.contains('failed to open video decoder') ||
          (text.contains('decoder') &&
              (text.contains('bvc2') || text.contains('bytevc2'))));
  return {
    'message': '媒体播放失败，请重试或切换清晰度',
    if (videoDecoder) 'isVideoDecoderError': true,
    if (videoDecoder) 'errorCode': 4005,
  };
}

class _DesktopPlayer {
  _DesktopPlayer(this.id, this.emit) {
    video = VideoController(player);
    requestVideoControllerFrame();
    void event(String type, dynamic value) {
      if (!disposed && !_reopening) {
        emit({'playerId': id, 'type': type, 'value': value});
      }
    }

    String? videoDecoderLog;
    subscriptions.addAll([
      player.stream.position.listen((v) => event('position', v.inMilliseconds)),
      player.stream.duration.listen((v) => event('duration', v.inMilliseconds)),
      player.stream.playing.listen((v) {
        AppLog.d('desktop-player', 'id=$id playing=$v');
        if (v && !disposed) {
          audioDiagnostics?.schedule('play');
        } else {
          audioDiagnostics?.cancel();
        }
        event('playing', v);
      }),
      player.stream.buffering.listen((v) => event('buffering', v)),
      player.stream.completed.listen((v) {
        if (v) audioDiagnostics?.cancel();
        event('completed', v);
      }),
      player.stream.width.listen((_) => _size()),
      player.stream.height.listen((_) => _size()),
      player.stream.error.listen((message) {
        // 界面只给通用提示；原始错误（解码器、HTTP 状态、解密）留在日志里排查。
        AppLog.w('desktop-player', 'id=$id mpv error: $message');
        event(
          'error',
          desktopPlaybackFailure(message, videoDecoderLog: videoDecoderLog),
        );
        videoDecoderLog = null;
      }),
      // 默认只有 error 级会到这里；诊断构建放宽到 info，能看到开流、
      // 选轨、编码格式、硬解是否生效等起播过程。
      player.stream.log.listen((log) {
        // media_kit emits the structured log before the same error text.
        // For unknown MP4 tags libmpv omits the codec name entirely, and
        // only the vd prefix distinguishes video from audio.
        if (log.level == 'error' && log.prefix == 'vd') {
          videoDecoderLog = log.text;
        }
        AppLog.d(
          'mpv',
          'id=$id [${log.prefix}] ${log.level}: ${log.text.trimRight()}',
        );
      }),
    ]);
    unawaited(
      video.waitUntilFirstFrameRendered.then((_) => event('firstFrame', true)),
    );
  }
  final int id;
  final void Function(Map<String, dynamic>) emit;
  final player = Player(
    configuration: const PlayerConfiguration(
      logLevel: desktopPlayerDiagnostics ? MPVLogLevel.info : MPVLogLevel.error,
    ),
  );
  late final VideoController video;
  late final WindowsAudioDiagnostics? audioDiagnostics = Platform.isWindows
      ? WindowsAudioDiagnostics(
          id: id,
          readProperty: (key) =>
              (player.platform as NativePlayer).getProperty(key),
          log: (message) => AppLog.i('windows-audio', message),
        )
      : null;
  final subscriptions = <StreamSubscription<dynamic>>[];
  final ready = Completer<void>();
  DesktopMedia? media;
  bool disposed = false;
  bool _reopening = false;
  Future<void> _reopenQueue = Future<void>.value();
  Future<void> open(String url, String key, {Object? startPositionMs}) async {
    ready.future.ignore();
    try {
      var playbackUrl = url;
      if (key.isNotEmpty) {
        final session = await DesktopMedia.open(url, key);
        if (disposed) {
          session.close();
          return;
        }
        media = session;
        playbackUrl = session.url;
      }
      // Plain audio/video follows the original URI player contract. Some
      // public audio origins return 200 only and must not require CENC Range I/O.
      if (disposed) return;
      await player.open(
        desktopPlaybackMedia(playbackUrl, startPositionMs),
        play: false,
      );
      AppLog.d('desktop-player', 'id=$id opened paused');
      if (disposed) return;
      ready.complete();
      emit({'playerId': id, 'type': 'created', 'value': id});
      _size();
    } catch (error) {
      if (!ready.isCompleted) ready.completeError(StateError('无法打开媒体'));
      final value = desktopOpenFailure(id, error);
      if (!disposed) {
        emit({'playerId': id, 'type': 'error', 'value': value});
      }
      media?.close();
    }
  }

  /// 复用当前 mpv 实例换源，新源打开后才释放旧代理会话。
  ///
  /// 这条路径专门给 iOS 后台用：后台新建 `Player()` 会卡在音频输出初始化
  /// （实测 25 秒超时都回不来），而同一个实例 `open()` 新地址是可行的。
  Future<void> reopen(String url, String key, int request) {
    final operation = _reopenQueue.then((_) => _reopen(url, key, request));
    _reopenQueue = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _reopen(String url, String key, int request) async {
    if (disposed) return;
    DesktopMedia? nextMedia;
    final previousMedia = media;
    _reopening = true;
    try {
      var playbackUrl = url;
      if (key.isNotEmpty) {
        final session = await DesktopMedia.open(url, key);
        nextMedia = session;
        if (disposed) {
          session.close();
          return;
        }
        playbackUrl = session.url;
      }
      if (disposed) return;
      await player.open(desktopPlaybackMedia(playbackUrl, null), play: false);
      AppLog.d('desktop-player', 'id=$id reopened paused');
      if (disposed) return;
      media = nextMedia;
      previousMedia?.close();
      _reopening = false;
      for (final entry in {
        'position': player.state.position.inMilliseconds,
        'duration': player.state.duration.inMilliseconds,
        'playing': false,
        'playWhenReady': false,
        'completed': false,
      }.entries) {
        emit({'playerId': id, 'type': entry.key, 'value': entry.value});
      }
      emit({
        'playerId': id,
        'type': 'reopened',
        'value': id,
        'requestId': request,
      });
      _size();
    } catch (error) {
      nextMedia?.close();
      final value = desktopOpenFailure(id, error);
      if (!disposed) {
        emit({
          'playerId': id,
          'type': 'error',
          'value': value,
          'requestId': request,
        });
      }
    } finally {
      _reopening = false;
      if (disposed) nextMedia?.close();
    }
  }

  void _size() {
    if (!disposed) {
      emit({
        'playerId': id,
        'type': 'videoSize',
        'width': player.state.width ?? 0,
        'height': player.state.height ?? 0,
        'rotationCorrection': 0,
      });
    }
  }

  Future<void> command(String method, Map args) async {
    await ready.future;
    if (disposed) return;
    AppLog.d('desktop-player', 'id=$id command=$method');
    switch (method) {
      case 'play':
        await player.play();
        emit({'playerId': id, 'type': 'playWhenReady', 'value': true});
      case 'pause':
        await player.pause();
        emit({'playerId': id, 'type': 'playWhenReady', 'value': false});
      case 'seek':
        await player.seek(
          Duration(milliseconds: (args['positionMs'] as num).toInt()),
        );
        if (!disposed && player.state.playing) {
          audioDiagnostics?.schedule('seek');
        }
      case 'setRate':
        await player.setRate((args['rate'] as num).toDouble());
      case 'setVolume':
        final volume = (args['volume'] as num).clamp(0, 1).toDouble() * 100;
        audioDiagnostics?.requestedVolume = volume;
        await player.setVolume(volume);
        if (!disposed && player.state.playing) {
          audioDiagnostics?.schedule('volume');
        }
      default:
        throw MissingPluginException(method);
    }
  }

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    audioDiagnostics?.cancel();
    if (!ready.isCompleted) ready.complete();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    try {
      await player.stop();
      final native = player.platform;
      if (native is NativePlayer) {
        final deadline = DateTime.now().add(const Duration(milliseconds: 500));
        while (DateTime.now().isBefore(deadline)) {
          try {
            if (await native.getProperty('idle-active') == 'yes') break;
          } catch (_) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
      await player.dispose();
    } finally {
      media?.close();
    }
  }
}
