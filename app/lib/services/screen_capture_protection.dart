import 'package:flutter/foundation.dart';

import 'desktop_platform.dart';
import 'platform_channel.dart';

/// Android can exclude this app window from system screenshots and recordings.
/// Other platforms currently expose no equivalent app-window protection API.
class ScreenCaptureProtection {
  ScreenCaptureProtection._();

  static final instance = ScreenCaptureProtection._();

  static const channelName = 'fqapp/screen_capture';

  static bool get supported => isAndroidPlatform;

  final enabled = ValueNotifier<bool>(false);
  bool _loaded = false;
  Future<bool>? _loading;

  Future<bool> load() {
    if (!supported) {
      enabled.value = false;
      _loaded = true;
      return Future<bool>.value(true);
    }
    if (_loaded) return Future<bool>.value(true);
    return _loading ??= _loadAndroid();
  }

  Future<bool> _loadAndroid() async {
    try {
      final value = await const AppMethodChannel(
        channelName,
      ).invokeMethod<bool>('getEnabled');
      if (value == null) return false;
      enabled.value = value;
      _loaded = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _loading = null;
    }
  }

  /// Returns true only when Android persisted the preference and applied the
  /// corresponding Window flag.
  Future<bool> setEnabled(bool value) async {
    if (!supported) return false;
    try {
      final applied = await const AppMethodChannel(
        channelName,
      ).invokeMethod<bool>('setEnabled', value);
      if (applied != true) return false;
      enabled.value = value;
      _loaded = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    enabled.value = false;
    _loaded = false;
    _loading = null;
  }
}
