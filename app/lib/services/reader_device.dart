import 'platform_channel.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'reader_background_store.dart';
import 'reader_menu_settings.dart';
import 'reader_style_store.dart';

class ReaderDeviceStatus {
  final DateTime time;
  final int? battery;
  final bool charging;
  final double? systemBrightness;

  const ReaderDeviceStatus({
    required this.time,
    this.battery,
    this.charging = false,
    this.systemBrightness,
  });

  factory ReaderDeviceStatus.fromMap(Map<dynamic, dynamic> value) {
    final battery = value['battery'];
    final brightness = value['systemBrightness'];
    final timestamp = value['timestamp'];
    return ReaderDeviceStatus(
      time: timestamp is int
          ? DateTime.fromMillisecondsSinceEpoch(timestamp)
          : DateTime.now(),
      battery: battery is int && battery >= 0 && battery <= 100
          ? battery
          : null,
      charging: value['charging'] == true,
      systemBrightness: brightness is num && brightness.isFinite
          ? brightness.toDouble().clamp(0.02, 1)
          : null,
    );
  }
}

class ReaderFont {
  final String path;
  final String name;

  const ReaderFont({required this.path, required this.name});
}

class ReaderBackgroundImage {
  final String path;
  final String name;

  const ReaderBackgroundImage({required this.path, required this.name});
}

// Note: 阅读亮度按会话恢复，系统广播更新时间、电量；见
// .agents/notes/implemented/feature/2026-09-10-reader-interface.md
class ReaderDevice {
  static const _channel = AppMethodChannel('fqapp/reader');
  static const _events = AppEventChannel('fqapp/reader/events');
  static final _eventStream = _events.receiveBroadcastStream();
  static int _nextSession = 0;
  final String _session =
      '${DateTime.now().microsecondsSinceEpoch}-${_nextSession++}';
  bool _closed = false;

  Stream<ReaderDeviceStatus> get changes => _eventStream
      .where((event) => event is Map && event['session'] == _session)
      .map((event) => ReaderDeviceStatus.fromMap(event as Map));

  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async {
    if (_closed) return null;
    try {
      final value = await _channel.invokeMapMethod<dynamic, dynamic>('start', {
        'session': _session,
        'brightness': followSystem ? -1.0 : brightness,
      });
      return _closed || value == null
          ? null
          : ReaderDeviceStatus.fromMap(value);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> setBrightness({
    required bool followSystem,
    required double brightness,
  }) async {
    if (_closed) return false;
    try {
      return await _channel.invokeMethod<bool>('setBrightness', {
            'session': _session,
            'brightness': followSystem ? -1.0 : brightness,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Keeps the screen on while the reader is open (阅读时保持常亮). Window
  /// flag scoped to the activity, so it clears itself when the reader closes
  /// even if the Dart side never calls this again.
  Future<void> keepScreenOn(bool on) async {
    try {
      await _channel.invokeMethod<void>('keepScreenOn', {
        'on': on,
        if (Platform.operatingSystem == 'ohos') 'session': _session,
      });
    } on MissingPluginException {
      // No Android bridge (desktop): nothing to hold awake.
    } on PlatformException {
      // Activity detachment clears the flag with the window.
    }
  }

  static bool get supportsOrientation =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  int? _orientation;
  bool _readerVisible = true;
  int _routeGeneration = 0;

  void updateOrientationRoute(
    BuildContext context,
    ValueChanged<ReaderMenuSettings?> onReturn,
  ) {
    if (!supportsOrientation) return;
    final route = ModalRoute.of(context);
    final visible =
        TickerMode.valuesOf(context).enabled && route?.isActive != false;
    if (_readerVisible == visible) return;
    _readerVisible = visible;
    final generation = ++_routeGeneration;
    if (!visible) {
      unawaited(syncOrientation(null));
      return;
    }
    unawaited(_resumeOrientation(route, generation, onReturn));
  }

  Future<void> _resumeOrientation(
    ModalRoute<dynamic>? route,
    int generation,
    ValueChanged<ReaderMenuSettings?> onReturn,
  ) async {
    do {
      await WidgetsBinding.instance.endOfFrame;
      if (_closed || generation != _routeGeneration) return;
    } while (route?.secondaryAnimation?.status == AnimationStatus.reverse);
    ReaderMenuSettings? settings;
    try {
      settings = await ReaderMenuSettings.load();
    } on PlatformException {
      settings = null;
    }
    if (!_closed && generation == _routeGeneration) onReturn(settings);
  }

  Future<void> syncOrientation(int? mode) async {
    if (_closed || !supportsOrientation) return;
    final orientation = _readerVisible ? mode : null;
    final previous = _orientation;
    if (previous == orientation) return;
    _orientation = orientation;
    try {
      await _channel.invokeMethod<void>('setReaderOrientation', {
        'session': _session,
        'orientation': orientation,
      });
    } on MissingPluginException {
      if (_orientation == orientation) _orientation = previous;
    } on PlatformException {
      if (_orientation == orientation) _orientation = previous;
    }
  }

  Future<void> configureReader({
    required bool bodyToCutout,
    required bool avoidCutout,
  }) async {
    if (_closed) return;
    try {
      await _channel.invokeMethod<void>('configureReader', {
        'bodyToCutout': bodyToCutout,
        'avoidCutout': avoidCutout,
        'session': _session,
      });
    } on MissingPluginException {
      /* Desktop uses the existing window geometry. */
    } on PlatformException {
      /* Retry when the activity is resumed. */
    }
  }

  Future<void> suspend() {
    _orientation = null;
    return _finish('suspend');
  }

  // Android 16 enforces edge-to-edge; hide bars through WindowInsetsController
  // without switching the window back to a legacy full-screen layout.
  Future<void> setImmersive(
    bool enabled, {
    bool showStatusBar = false,
    bool showNavigationBar = false,
  }) async {
    if (_closed) return;
    try {
      await _channel.invokeMethod<void>('setImmersive', {
        'session': _session,
        'enabled': enabled,
        'showStatusBar': showStatusBar,
        'showNavigationBar': showNavigationBar,
      });
    } on MissingPluginException {
      // Other hosts keep the SafeArea fallback.
    } on PlatformException {
      // Activity reattachment/resume retries the request.
    }
  }

  Future<void> close() {
    _closed = true;
    return _finish('stop');
  }

  Future<void> _finish(String method) async {
    try {
      await _channel.invokeMethod<void>(method, {'session': _session});
    } on MissingPluginException {
      // Reading remains available on platforms without the Android bridge.
    } on PlatformException {
      // Activity/engine detachment also restores the native window.
    }
  }

  Future<ReaderFont?> pickFont() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('pickFont');
    if (value == null || _closed) return null;
    final path = value['path'];
    final name = value['name'];
    if (path is! String || path.isEmpty || name is! String) return null;
    return ReaderFont(path: path, name: name);
  }

  Future<ReaderBackgroundImage?> pickBackgroundImage() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('pickImage');
    if (value == null || _closed) return null;
    final name = value['name'];
    if (name is! String) return null;
    final path = value['path'];
    if (path is String && path.isNotEmpty) {
      final privatePath = await ReaderBackgroundStore.instance.importFile(
        path,
        name,
      );
      return ReaderBackgroundImage(path: privatePath, name: name);
    }
    final rawBytes = value['bytes'];
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : rawBytes is List<int>
        ? Uint8List.fromList(rawBytes)
        : null;
    if (bytes == null || bytes.isEmpty) return null;
    final privatePath = await ReaderBackgroundStore.instance.importBytes(
      bytes,
      name,
    );
    return ReaderBackgroundImage(path: privatePath, name: name);
  }

  Future<void> deleteBackgroundImage(String path) async {
    if (await ReaderStyleStore.instance.referencesBackgroundImage(path)) return;
    await ReaderBackgroundStore.instance.delete(path);
  }
}

/// Thrown when the process has already imported [ReaderFonts.maxFamilies]
/// distinct fonts. Flutter's font collection has no unload API, so refusing to
/// import more is the only way to keep engine memory bounded.
class ReaderFontLimitException implements Exception {
  const ReaderFontLimitException();

  @override
  String toString() => '已导入字体数量达到上限';
}

/// Each imported file has a content-addressed path, so loaded families can be
/// reused across chapters and subsequent visits to the reader.
class ReaderFonts {
  /// Bound on the path -> family cache so it cannot grow for the whole process
  /// lifetime. Evicting a path does not unload the engine family, but the next
  /// load of the same file simply creates a new family (counted below).
  static const int maxCachedPaths = 8;

  /// Flutter cannot unload a loaded family, so cap how many may be created.
  static const int maxFamilies = 16;

  static final Map<String, Future<String>> _families = {};
  static final List<String> _order = [];
  static int _nextFamily = 0;
  static int _loadedFamilies = 0;

  /// Test seam: replaces the real file/FontLoader path in unit tests.
  @visibleForTesting
  static Future<void> Function(String path)? debugLoader;

  static Future<String?> load(String path) async {
    if (path.isEmpty) return null;
    final pending = _families[path];
    if (pending != null) {
      _touch(path);
      return pending;
    }
    if (_loadedFamilies >= maxFamilies) {
      throw const ReaderFontLimitException();
    }
    // Reserve the slot synchronously so concurrent loads cannot all pass the
    // check before any of them finishes.
    _loadedFamilies++;
    final request = _load(path);
    _families[path] = request;
    _order.add(path);
    _evict();
    try {
      return await request;
    } catch (_) {
      _loadedFamilies--;
      // Only drop the entry when it is still this request: the path may have
      // been evicted and re-requested while this one was in flight.
      if (identical(_families[path], request)) {
        _families.remove(path);
        _order.remove(path);
      }
      rethrow;
    }
  }

  static void _touch(String path) {
    _order.remove(path);
    _order.add(path);
  }

  static void _evict() {
    while (_order.length > maxCachedPaths) {
      _families.remove(_order.removeAt(0));
    }
  }

  static Future<String> _load(String path) async {
    final family = 'ReaderImported${_nextFamily++}';
    final debug = debugLoader;
    if (debug != null) {
      await debug(path);
      return family;
    }
    final file = File(path);
    final length = await file.length();
    if (length < 12 || length > 32 * 1024 * 1024) {
      throw const FormatException('字体文件大小不受支持');
    }
    final bytes = await file.readAsBytes();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    return family;
  }

  @visibleForTesting
  static int get debugLoadedFamilies => _loadedFamilies;

  @visibleForTesting
  static int get debugCachedPaths => _families.length;

  @visibleForTesting
  static void debugReset() {
    _families.clear();
    _order.clear();
    _nextFamily = 0;
    _loadedFamilies = 0;
    debugLoader = null;
  }
}
