import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_player.dart';

/// One listening session can span many native players (even one per sentence).
/// Keep its volume independent of the short-video default mute preference.
abstract final class DesktopListeningVolume {
  static const key = 'desktop_listening_volume';
  static final _level = ValueNotifier<double>(1);
  static ValueListenable<double> get level => _level;
  static double? _saved;
  static Timer? _save;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble(key);
    if (saved != null && saved.isFinite && saved > 0 && saved <= 1) {
      _saved = saved;
      _level.value = saved;
    }
  }

  static bool get hasSelection => _saved != null || _level.value == 0;

  static double unmute() => _saved ?? .5;

  static void select(double value) {
    if (!value.isFinite) return;
    final next = value.clamp(0.0, 1.0);
    _level.value = next;
    if (next == 0) return;
    _saved = next;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble(key, next);
      } catch (_) {
        // The current session still uses the in-memory level.
      }
    });
  }

  static Future<void> apply(NativePlayer? player) async {
    if (player == null || !player.isCreated) return;
    try {
      // During episode changes the new player is not exposed to the UI yet.
      // An older pending write must settle at the latest level before play.
      double sent;
      do {
        sent = _level.value;
        await player.setVolume(sent);
      } while (player.isCreated && sent != _level.value);
    } catch (_) {
      // Playback can move to the next chapter while the command is pending.
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _save?.cancel();
    _saved = null;
    _level.value = 1;
  }
}
