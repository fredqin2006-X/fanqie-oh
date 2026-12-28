import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// HarmonyOS background picture-in-picture playback (off by default).
///
/// Upstream v1.0.208 removed its Android overlay window. The HarmonyOS build
/// keeps the feature because its native side uses the system PiP controller.
abstract final class HarmonyFloatingWindow {
  static const _key = 'player_floating_window_enabled';

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.ohos;

  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded || !supported) return;
    _loaded = true;
    try {
      final preferences = await SharedPreferences.getInstance();
      enabled.value = preferences.getBool(_key) ?? false;
    } catch (_) {
      // 异常时退回默认关闭
    }
  }

  static Future<void> setEnabled(bool value) async {
    enabled.value = value;
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_key, value);
    } catch (_) {
      // 忽略持久化失败
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _loaded = false;
    enabled.value = false;
  }
}
