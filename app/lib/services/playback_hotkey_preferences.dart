import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'boss_key_preferences.dart';

class PlaybackHotkeyPreferences {
  PlaybackHotkeyPreferences._();

  static final instance = PlaybackHotkeyPreferences._();
  static const enabledKey = 'playback_hotkey_enabled';
  static const shortcutKey = 'playback_hotkey_shortcut';
  static const defaultShortcut = BossKeyShortcut(
    ctrl: true,
    alt: true,
    key: 'P',
  );

  final enabled = ValueNotifier(false);
  final shortcut = ValueNotifier(defaultShortcut);
  bool _loaded = false;
  Future<void>? _loading;

  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      enabled.value = sp.getBool(enabledKey) ?? false;
      shortcut.value =
          BossKeyShortcut.tryDecode(sp.getString(shortcutKey)) ??
          defaultShortcut;
      _loaded = true;
    } catch (_) {
      // Optional desktop setting: a temporary storage failure leaves it off.
    } finally {
      _loading = null;
    }
  }

  Future<bool> setEnabled(bool value) async {
    final sp = await SharedPreferences.getInstance();
    if (!await sp.setBool(enabledKey, value)) return false;
    enabled.value = value;
    return true;
  }

  Future<bool> setShortcut(BossKeyShortcut value) async {
    if (!value.isValid) return false;
    final sp = await SharedPreferences.getInstance();
    if (!await sp.setString(shortcutKey, value.encode())) return false;
    shortcut.value = value;
    return true;
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    enabled.value = false;
    shortcut.value = defaultShortcut;
  }
}
