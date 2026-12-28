import 'package:flutter/services.dart';

import 'platform_channel.dart';
import 'theme_package.dart';

/// Synchronizes the active theme's [ThemeNavigationSpec.launcherIcon] with the
/// native Android (`<activity-alias>`) or iOS (`setAlternateIconName`) app icon.
/// Safely no-ops on desktop platforms or unit tests where the channel is absent.
class ThemeLauncherIconService {
  static const _channel = AppMethodChannel('fqapp/launcher_icon');
  static String? _lastApplied;

  static Future<bool> isSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> currentIcon() async {
    try {
      final raw = await _channel.invokeMethod<String>('getIcon');
      return raw != null && ThemeNavigationSpec.launcherIcons.contains(raw)
          ? raw
          : 'default';
    } on MissingPluginException {
      return 'default';
    } on PlatformException {
      return 'default';
    }
  }

  /// Applies [icon] on supported mobile platforms. Skips redundant native calls
  /// if [icon] was already applied in this process.
  static Future<bool> syncIcon(String icon) async {
    final normalized = ThemeNavigationSpec.launcherIcons.contains(icon)
        ? icon
        : 'default';
    if (_lastApplied == normalized) return true;
    try {
      final applied =
          await _channel.invokeMethod<bool>('setIcon', normalized) ?? false;
      if (applied) _lastApplied = normalized;
      return applied;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Test helper to clear cached state between unit tests.
  static void resetCacheForTest() {
    _lastApplied = null;
  }
}
