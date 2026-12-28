import 'dart:async';
import 'dart:ui' show AppExitResponse, AppExitType, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'app_log.dart';
import 'desktop_platform.dart';
import 'desktop_window_geometry.dart';
import 'platform_channel.dart';

bool get isLinuxDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

/// Linux media uses the shared desktop player; other channels remain explicit.
class LinuxPlatform with WindowListener {
  static final _instance = LinuxPlatform();
  static Future<void> Function()? beforeClose;
  static Future<void>? localDataInitialization;

  /// How long an accepted exit request is trusted before a later close attempt
  /// retries it. A request the engine reports as accepted must not be able to
  /// leave the window permanently unclosable when the process keeps running.
  @visibleForTesting
  static Duration exitRetryDelay = const Duration(seconds: 2);

  bool _closing = false;
  bool _cleanedUp = false;
  bool _boundsTrackingReady = false;
  bool _applyingBounds = false;
  Timer? _boundsSaveTimer;
  SavedWindowBounds? _lastNormalBounds;
  DateTime? _exitRequestedAt;
  StreamSubscription<dynamic>? _sessionEvents;

  static const _boundsSaveDebounce = Duration(milliseconds: 350);

  static Future<void> install() async {
    await windowManager.ensureInitialized();
    windowManager.addListener(_instance);
    await windowManager.setPreventClose(true);
    unawaited(_instance._restoreWindowBounds());
    PlatformChannels.events = (name) {
      if (name == 'fqapp/native_player/events' ||
          name == 'fqapp/reader/events') {
        return DesktopPlatform.instance.events(name);
      }
      if (name == 'fqapp/system_tts_events' ||
          name == 'fqapp/desktop_session_events') {
        return EventChannel(name).receiveBroadcastStream();
      }
      return const Stream.empty();
    };
    const MethodChannel('fqapp/native_player').setMethodCallHandler(
      (call) => PlatformChannels.notify(
        'fqapp/native_player',
        call.method,
        call.arguments,
      ),
    );
    await _instance._sessionEvents?.cancel();
    _instance._sessionEvents =
        const EventChannel(
          'fqapp/desktop_session_events',
        ).receiveBroadcastStream().listen(
          DesktopSystemSession.instance.accept,
          onError: (Object error) =>
              AppLog.w('session', 'Linux session unavailable: $error'),
        );
    try {
      final caps = await const MethodChannel(
        'fqapp/desktop_session',
      ).invokeMapMethod<String, dynamic>('capabilities');
      if (caps?['locked'] is bool) {
        DesktopSystemSession.instance.accept({
          'type': 'locked',
          'value': caps!['locked'],
        });
      }
      AppLog.w('session', 'Lock reliability unverified; subscriptions: $caps');
    } on PlatformException catch (error) {
      AppLog.w('session', 'Session unavailable: ${error.code}');
    } on MissingPluginException {
      AppLog.w('session', 'Native session bridge missing');
    }
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel == 'fqapp/system_tts' ||
          (channel == 'fqapp/native_player' &&
              (method == 'startListenForeground' ||
                  method == 'stopListenForeground'))) {
        return MethodChannel(channel).invokeMethod<dynamic>(method, arguments);
      }
      if (channel == 'fqapp/native_player' || channel == 'fqapp/reader') {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/library_backup' &&
          (method == 'saveBackup' || method == 'openBackup')) {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/downloads' &&
          (method == 'saveText' ||
              method == 'saveBytes' ||
              method == 'saveImage' ||
              method == 'getDefaultExportDirectory' ||
              method == 'pickExportDirectory' ||
              method == 'releaseExportDirectory' ||
              method == 'openFile')) {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      if (channel == 'fqapp/local_books' &&
          (method == 'pickBookFile' ||
              method == 'pickBookFiles' ||
              method == 'pickBookFolder' ||
              method == 'readPickedBook' ||
              method == 'releasePickedBooks')) {
        return DesktopPlatform.instance.invoke(channel, method, arguments);
      }
      throw PlatformException(
        code: 'unsupported_platform',
        message: 'Linux 实验版暂不支持此平台功能',
      );
    };
  }

  Future<void> _restoreWindowBounds() async {
    _applyingBounds = true;
    try {
      final initialBounds = await _safeGetBounds();
      if (initialBounds == null) return;
      final saved = await DesktopWindowBoundsStore.instance
          .loadNormal()
          .timeout(const Duration(milliseconds: 300), onTimeout: () => null);
      if (saved != null && saved.isValid) {
        final displays = await _queryDisplayWorkAreas();
        final resolved = resolveRestoredWindowBounds(
          saved: saved,
          workAreas: displays.all,
          primaryWorkArea: displays.primary,
          defaultSize: normalDesktopDefaultSize(displays.primary),
          minSize: normalDesktopMinSize(displays.primary),
        );
        try {
          if (resolved.rect != null) {
            await windowManager.setBounds(resolved.rect);
          } else {
            await windowManager.setSize(resolved.size);
          }
          if (resolved.maximized) {
            await windowManager.maximize();
          }
        } catch (_) {}
        _lastNormalBounds = resolved.rect != null
            ? SavedWindowBounds.fromRect(
                resolved.rect!,
                maximized: resolved.maximized,
              )
            : SavedWindowBounds.fromRect(
                initialBounds,
                maximized: resolved.maximized,
              );
      } else {
        final captured = SavedWindowBounds.fromRect(initialBounds);
        if (captured.isValid) _lastNormalBounds = captured;
      }
      _boundsTrackingReady = true;
    } catch (_) {
      // Optional desktop window memory: never disrupt Linux startup.
    } finally {
      _applyingBounds = false;
    }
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
      for (final display in await screenRetriever.getAllDisplays()) {
        all.add(desktopDisplayWorkArea(display));
      }
    } catch (_) {}
    if (all.isEmpty) all.add(primary);
    return (primary: primary, all: all);
  }

  Future<Rect?> _safeGetBounds() async {
    try {
      return await windowManager.getBounds();
    } catch (_) {
      return null;
    }
  }

  void _scheduleSaveBounds() {
    if (!_boundsTrackingReady || _applyingBounds) return;
    _boundsSaveTimer?.cancel();
    _boundsSaveTimer = Timer(_boundsSaveDebounce, () {
      unawaited(_captureAndSaveBounds());
    });
  }

  Future<void> _captureAndSaveBounds() async {
    if (!_boundsTrackingReady || _applyingBounds) return;
    try {
      if (!await windowManager.isVisible()) return;
      if (await windowManager.isMinimized()) return;
      if (await windowManager.isFullScreen()) return;
      final isMaximized = await windowManager.isMaximized();
      if (isMaximized) {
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
    } catch (_) {
      // Best-effort persistence on Linux/GTK.
    }
  }

  @override
  void onWindowResize() => _scheduleSaveBounds();

  @override
  void onWindowMove() => _scheduleSaveBounds();

  @override
  void onWindowMaximize() => _scheduleSaveBounds();

  @override
  void onWindowUnmaximize() => _scheduleSaveBounds();

  @override
  Future<void> onWindowClose() async {
    _retryStaleExitRequest();
    if (_closing) return;
    _closing = true;
    _boundsSaveTimer?.cancel();

    try {
      if (_boundsTrackingReady) {
        try {
          await _captureAndSaveBounds();
        } catch (_) {}
      }
      try {
        // A stuck bootstrap (for example an unanswered keyring prompt) must not
        // leave the window unclosable.
        await localDataInitialization?.timeout(const Duration(seconds: 5));
      } catch (_) {
        // A failed or stuck bootstrap still permits closing.
      }
      await _cleanUpOnce();
    } finally {
      await _requestExit();
    }
  }

  /// Falls back out of a close that reported success but did not end the
  /// process: cleanup already ran, so the retry only repeats the exit request.
  void _retryStaleExitRequest() {
    if (!_closing) return;
    final requestedAt = _exitRequestedAt;
    if (requestedAt == null) return;
    if (DateTime.now().difference(requestedAt) < exitRetryDelay) return;
    AppLog.w('exit', '上次应用退出请求未生效，重试退出');
    _closing = false;
    _exitRequestedAt = null;
  }

  /// Storage is closed by the last step here, so a retried close must not run
  /// the whole sequence again while the process is still alive.
  Future<void> _cleanUpOnce() async {
    if (_cleanedUp) return;

    Future<void> cleanUp(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, stack) {
        AppLog.w('exit', 'Linux 关窗清理失败', error: error, stack: stack);
      }
    }

    final flushLocalData = beforeClose;
    if (flushLocalData != null) await cleanUp(flushLocalData);
    await cleanUp(DesktopPlatform.instance.disposeMedia);
    await cleanUp(
      () => const MethodChannel(
        'fqapp/system_tts',
      ).invokeMethod<void>('shutdown'),
    );
    await cleanUp(
      () => const MethodChannel(
        'fqapp/native_player',
      ).invokeMethod<void>('stopListenForeground'),
    );
    await cleanUp(
      () => const MethodChannel(
        'fqapp/desktop_session',
      ).invokeMethod<void>('setKeepScreenOn', {'on': false}),
    );
    await cleanUp(() async {
      await _sessionEvents?.cancel();
      _sessionEvents = null;
    });
    await cleanUp(AppLog.instance.flush);
    _cleanedUp = true;
  }

  Future<void> _requestExit() async {
    try {
      // Re-closing the GTK window can abort during Flutter view disposal.
      final response = await ServicesBinding.instance.exitApplication(
        AppExitType.required,
      );
      if (response == AppExitResponse.cancel) {
        throw StateError('Engine did not accept the required exit request');
      }
      _exitRequestedAt = DateTime.now();
    } catch (error, stack) {
      _closing = false;
      _exitRequestedAt = null;
      AppLog.w('exit', 'Linux 应用退出失败', error: error, stack: stack);
    }
  }
}
