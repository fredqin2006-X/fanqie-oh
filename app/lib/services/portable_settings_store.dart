import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_extras.dart';
import 'app_theme.dart';
import 'app_theme_style.dart';
import 'audio_preferences.dart';
import 'book_open_preferences.dart';
import 'classic_shelf_layout.dart';
import 'classic_shelf_header_preferences.dart';
import 'drama_feature_preferences.dart';
import 'haptic_preferences.dart';
import 'shelf_view_store.dart';
import 'startup_preferences.dart';
import 'text_replacement_store.dart';

/// Captures, sanitizes, and restores the strict portable allowlist of app
/// preferences & theme packages.
///
/// Explicitly EXCLUDES credentials, tokens, WebDAV passwords, AI API keys,
/// network proxy settings, LAN share settings, installed plugins, window
/// bounds, search history, `system_tts_engine`, `player_video_decoder`, and
/// device-local image/font paths.
class PortableSettingsStore {
  PortableSettingsStore._();

  static const Set<String> allowlist = portableSettingsAllowlist;

  static PortableSettingsBackup captureSettings(SharedPreferences sp) {
    final values = <String, Object>{};
    for (final key in allowlist) {
      final raw = sp.get(key);
      if (raw == null) continue;
      if (key == 'reader_style_v1' && raw is String) {
        final sanitized = _sanitizeReaderStyleJson(raw);
        if (sanitized != null) values[key] = sanitized;
        continue;
      }
      if (raw is bool || raw is int) {
        values[key] = raw;
      } else if (raw is double && raw.isFinite) {
        values[key] = raw;
      } else if (raw is String &&
          raw.length <= PortableSettingsBackup.maxStringLength) {
        values[key] = raw;
      } else if (raw is List) {
        final list = [
          for (final item in raw)
            if (item is String) item,
        ];
        values[key] = List<String>.unmodifiable(list);
      }
    }
    return PortableSettingsBackup(values: Map.unmodifiable(values));
  }

  /// Strips custom image paths (`bgType* == 2` -> clear `bgStr*` & reset to 0)
  /// from serialized `reader_style_v1` JSON.
  static String? _sanitizeReaderStyleJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      for (final suffix in ['', 'Day', 'Night', 'Dark']) {
        final typeKey = 'bgType$suffix';
        final strKey = 'bgStr$suffix';
        if (map[typeKey] == 2) {
          map[typeKey] = 0;
          map[strKey] = '';
        }
      }
      if (map['configs'] is List) {
        final cleanedConfigs = <dynamic>[];
        for (final item in map['configs'] as List) {
          if (item is Map) {
            final cfg = Map<String, dynamic>.from(item);
            if (cfg['bgType'] == 2) {
              cfg['bgType'] = 0;
              cfg['bgStr'] = '';
            }
            if (cfg['bgTypeNight'] == 2) {
              cfg['bgTypeNight'] = 0;
              cfg['bgStrNight'] = '';
            }
            cleanedConfigs.add(cfg);
          } else {
            cleanedConfigs.add(item);
          }
        }
        map['configs'] = cleanedConfigs;
      }
      return jsonEncode(map);
    } catch (_) {
      return null;
    }
  }

  static Future<int> applySettings(
    SharedPreferences sp,
    PortableSettingsBackup backup, {
    bool replace = false,
  }) async {
    if (replace) {
      for (final key in allowlist) {
        if (!backup.values.containsKey(key) && sp.containsKey(key)) {
          await sp.remove(key);
        }
      }
    }
    var applied = 0;
    for (final entry in backup.values.entries) {
      final key = entry.key;
      if (!allowlist.contains(key)) continue;
      final value = entry.value;
      if (!replace && sp.containsKey(key)) {
        // Fill-gap merge preserves device-local choices unless replacing/rolling back.
        continue;
      }
      if (value is bool) {
        await sp.setBool(key, value);
        applied++;
      } else if (value is int) {
        await sp.setInt(key, value);
        applied++;
      } else if (value is double) {
        await sp.setDouble(key, value);
        applied++;
      } else if (value is String) {
        final toWrite = key == 'reader_style_v1'
            ? (_sanitizeReaderStyleJson(value) ?? value)
            : value;
        await sp.setString(key, toWrite);
        applied++;
      } else if (value is List<String>) {
        await sp.setStringList(key, value);
        applied++;
      }
    }
    return applied;
  }

  static ThemeBackup captureTheme(SharedPreferences sp) {
    final mode = sp.getString(themeModeKey);
    final eink = sp.getBool(einkModeKey);
    final oled = sp.getBool(oledModeKey);
    final transition = sp.getBool(themeTransitionEnabledKey);
    final style = sp.getString(AppThemeStyleStore.storageKey);
    String? selectedId;
    final packages = <Map<String, dynamic>>[];
    final rawLibrary = sp.getString(AppThemeStyleStore.libraryKey);
    if (rawLibrary != null) {
      try {
        final decoded = jsonDecode(rawLibrary);
        if (decoded is Map &&
            decoded['version'] == 1 &&
            decoded['themes'] is List) {
          if (decoded['selectedId'] is String) {
            selectedId = decoded['selectedId'] as String;
          }
          final ids = <String>{};
          for (final entry in decoded['themes'] as List) {
            final pkg = ThemeBackup.validateAndSanitizePackageJson(entry);
            if (pkg != null && ids.add(pkg['id'] as String)) {
              packages.add(pkg);
            }
          }
        }
      } catch (_) {}
    }
    return ThemeBackup(
      themeMode: mode,
      einkMode: eink,
      oledMode: oled,
      themeTransitionEnabled: transition,
      appThemeStyle: style,
      selectedPackageId: selectedId,
      packages: List.unmodifiable(packages),
    );
  }

  /// Applies [backup] to SharedPreferences. Returns count of added/updated
  /// theme packages + changed theme flags.
  static Future<int> applyTheme(
    SharedPreferences sp,
    ThemeBackup backup, {
    bool replace = false,
  }) async {
    var changed = 0;
    if (replace) {
      if (backup.themeMode == null) {
        await sp.remove(themeModeKey);
      } else {
        await sp.setString(themeModeKey, backup.themeMode!);
        changed++;
      }
      if (backup.einkMode == null) {
        await sp.remove(einkModeKey);
      } else {
        await sp.setBool(einkModeKey, backup.einkMode!);
        changed++;
      }
      if (backup.oledMode == null) {
        await sp.remove(oledModeKey);
      } else {
        await sp.setBool(oledModeKey, backup.oledMode!);
        changed++;
      }
      if (backup.themeTransitionEnabled == null) {
        await sp.remove(themeTransitionEnabledKey);
      } else {
        await sp.setBool(
          themeTransitionEnabledKey,
          backup.themeTransitionEnabled!,
        );
        changed++;
      }
      if (backup.appThemeStyle == null) {
        await sp.remove(AppThemeStyleStore.storageKey);
      } else {
        await sp.setString(
          AppThemeStyleStore.storageKey,
          backup.appThemeStyle!,
        );
        changed++;
      }
      if (backup.packages.isEmpty && backup.selectedPackageId == null) {
        await sp.remove(AppThemeStyleStore.libraryKey);
      } else {
        final effectiveStyle =
            backup.appThemeStyle ?? AppThemeStyleStore.instance.value.name;
        await sp.setString(
          AppThemeStyleStore.libraryKey,
          jsonEncode({
            'version': 1,
            'style': effectiveStyle,
            'selectedId': backup.selectedPackageId,
            'themes': [
              for (final pkg in backup.packages)
                ThemeBackup.validateAndSanitizePackageJson(pkg) ?? pkg,
            ],
          }),
        );
        changed += backup.packages.length;
      }
      return changed;
    }

    // Merge mode: fill missing theme flags and add missing custom theme packages.
    if (backup.themeMode != null && !sp.containsKey(themeModeKey)) {
      await sp.setString(themeModeKey, backup.themeMode!);
      changed++;
    }
    if (backup.einkMode != null && !sp.containsKey(einkModeKey)) {
      await sp.setBool(einkModeKey, backup.einkMode!);
      changed++;
    }
    if (backup.oledMode != null && !sp.containsKey(oledModeKey)) {
      await sp.setBool(oledModeKey, backup.oledMode!);
      changed++;
    }
    if (backup.themeTransitionEnabled != null &&
        !sp.containsKey(themeTransitionEnabledKey)) {
      await sp.setBool(
        themeTransitionEnabledKey,
        backup.themeTransitionEnabled!,
      );
      changed++;
    }
    if (backup.appThemeStyle != null &&
        !sp.containsKey(AppThemeStyleStore.storageKey)) {
      await sp.setString(AppThemeStyleStore.storageKey, backup.appThemeStyle!);
      changed++;
    }
    if (backup.packages.isNotEmpty) {
      final current = captureTheme(sp);
      final existingIds = {
        for (final pkg in current.packages) pkg['id'] as String,
      };
      final additions = <Map<String, dynamic>>[
        for (final pkg in backup.packages)
          if (ThemeBackup.validateAndSanitizePackageJson(pkg) case final clean?
              when existingIds.add(clean['id'] as String))
            clean,
      ];
      if (additions.isNotEmpty) {
        final merged = [...current.packages, ...additions];
        final effectiveStyle =
            current.appThemeStyle ??
            backup.appThemeStyle ??
            AppThemeStyleStore.instance.value.name;
        final effectiveSelected =
            current.selectedPackageId ?? backup.selectedPackageId;
        await sp.setString(
          AppThemeStyleStore.libraryKey,
          jsonEncode({
            'version': 1,
            'style': effectiveStyle,
            'selectedId': effectiveSelected,
            'themes': merged,
          }),
        );
        changed += additions.length;
      }
    }
    return changed;
  }

  /// Refreshes all live in-memory preference stores & theme notifiers after a
  /// restore or snapshot rollback so UI updates take effect immediately.
  static Future<void> reloadAllInMemoryStores(SharedPreferences sp) async {
    themeModeNotifier.value = themeModeFromName(sp.getString(themeModeKey));
    einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
    oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
    themeTransitionEnabledNotifier.value =
        sp.getBool(themeTransitionEnabledKey) ?? true;
    await AppThemeStyleStore.instance.reloadFromPreferences(sp);
    StartupPreferences.instance.load(sp);
    await BookOpenPreferences.instance.reload();
    DramaFeaturePreferences.instance.load(sp);
    await HapticPreferences.instance.reload();
    await ShelfViewStore.instance.load();
    await ClassicShelfLayout.instance.load();
    await ClassicShelfHeaderPreferences.instance.load();
    await AudioPreferences.instance.reload();
    await TextReplacementStore.instance.reload();
  }
}
