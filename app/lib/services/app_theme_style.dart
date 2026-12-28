import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme_font_registry.dart';
import 'theme_launcher_icon.dart';
import 'theme_package.dart';

/// Visual presentation is independent from light/dark mode, reader paper and
/// the user's shelf layout. Unknown values preserve the existing archive UI.
enum AppThemeStyle {
  classic,
  archive,
  minimal,
  study;

  String get label => switch (this) {
    classic => '经典主题',
    archive => '档案主题',
    minimal => '极简主题',
    study => '书斋主题',
  };

  String get description => switch (this) {
    classic => '老版界面 · 封面书架 · 阅读统计',
    archive => '纸张底色 · 档案编号 · 留白排版',
    minimal => '中性底色 · 分组卡片 · 克制留白',
    study => '宣纸暖底 · 黛青点缀 · 温润圆角',
  };

  static AppThemeStyle fromStorage(Object? value) => switch (value) {
    'classic' => classic,
    'archive' => archive,
    'minimal' => minimal,
    'study' => study,
    _ => archive,
  };
}

/// Device-local theme selection. Loading cannot overwrite a newer UI choice,
/// and writes are serialized so rapid switching keeps the last choice on disk.
class AppThemeStyleStore extends ValueNotifier<AppThemeStyle> {
  AppThemeStyleStore({
    Future<SharedPreferences> Function()? preferences,
    AppThemeStyle missingStyle = AppThemeStyle.archive,
  }) : _missingStyle = missingStyle,
       _preferences = preferences ?? SharedPreferences.getInstance,
       super(missingStyle);

  /// The app-wide store uses the classic UI for a fresh install. Isolated
  /// stores keep the archive default unless their caller opts into a fallback.
  static final instance = AppThemeStyleStore(
    missingStyle: AppThemeStyle.classic,
  );
  static const storageKey = 'app_theme_style';
  static const libraryKey = 'app_theme_library_v1';

  List<ThemePackage> _themes = [];
  String? _selectedId;
  bool _hasLibraryState = false;
  List<ThemePackage> get themes => List.unmodifiable(_themes);
  String? get selectedId => _selectedId;
  ThemePackage? get selectedPackage {
    for (final theme in _themes) {
      if (theme.id == _selectedId) return theme;
    }
    return null;
  }

  String get selectedLabel => selectedPackage?.name ?? value.label;

  final Future<SharedPreferences> Function() _preferences;
  final AppThemeStyle _missingStyle;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();
  bool _loaded = false;
  int _revision = 0;
  bool _editingLibrary = false;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  static Object? _decodeLibrary(String snapshot) => jsonDecode(snapshot);

  Future<void> _load() async {
    final revision = _revision;
    try {
      final prefs = await _preferences();
      if (revision == _revision && _revision == 0) {
        final stored = prefs.get(storageKey);
        value = stored == null
            ? _missingStyle
            : AppThemeStyle.fromStorage(stored);
      }
      final snapshot = prefs.get(libraryKey);
      if (snapshot is String) {
        try {
          final decoded = snapshot.length < 64 * 1024
              ? jsonDecode(snapshot)
              : await compute(_decodeLibrary, snapshot);
          if (decoded is Map &&
              decoded['version'] == 1 &&
              decoded['themes'] is List) {
            final ids = <String>{};
            _themes = (decoded['themes'] as List)
                .map(ThemePackage.fromJson)
                .whereType<ThemePackage>()
                .where((theme) => ids.add(theme.id))
                .toList();
            _hasLibraryState = true;
            if (revision == _revision && _revision == 0) {
              _selectedId = decoded['selectedId'] is String
                  ? decoded['selectedId'] as String
                  : null;
              value =
                  selectedPackage?.baseStyle ??
                  AppThemeStyle.fromStorage(decoded['style']);
              if (selectedPackage == null) _selectedId = null;
            }
            _ensureSelectedFontLoaded();
            _syncSelectedLauncherIcon();
            notifyListeners();
          }
        } on FormatException {
          // A damaged optional library must not block startup or erase it.
        }
      }
      _loaded = true;
    } catch (_) {
      // An optional appearance preference must not block the app. Retry on the
      // next load; keep a choice already made in this session.
    } finally {
      _loading = null;
    }
  }

  void _ensureSelectedFontLoaded() {
    final typo = selectedPackage?.presentation(Brightness.light).typography;
    if (typo == null || typo.customFontPath == null) return;
    unawaited(
      ThemeFontRegistry.ensureLoaded(
        family: typo.customFontFamily,
        path: typo.customFontPath,
      ).then((loaded) {
        if (loaded) notifyListeners();
      }),
    );
  }

  void _syncSelectedLauncherIcon() {
    final icon =
        selectedPackage
            ?.presentation(Brightness.light)
            .navigation
            .launcherIcon ??
        'default';
    unawaited(ThemeLauncherIconService.syncIcon(icon));
  }

  /// Applies immediately. A false result means this session changed, but the
  /// choice could not be saved; the caller can show a retryable storage notice.
  Future<bool> select(AppThemeStyle style) {
    if (_editingLibrary) return Future<bool>.value(false);
    ++_revision;
    final wasCustom = _selectedId != null;
    _selectedId = null;
    value = style;
    _syncSelectedLauncherIcon();
    if (wasCustom) notifyListeners();
    // Finish loading an existing library before writing the new selection.
    // The in-memory style above remains immediate, including during startup.
    return load().then((_) => _save());
  }

  Future<bool> savePackage(ThemePackage theme, {bool select = false}) async {
    await load();
    if (!_loaded || _editingLibrary) return false;
    if (ThemePackage.fromJson(theme.toJson()) == null) return false;
    _editingLibrary = true;
    final revision = ++_revision;
    final previous = List<ThemePackage>.of(_themes);
    final selectedId = _selectedId;
    final style = value;
    _hasLibraryState = true;
    final index = _themes.indexWhere((item) => item.id == theme.id);
    if (index < 0) {
      _themes.add(theme);
    } else {
      _themes[index] = theme;
    }
    if (select) {
      _selectedId = theme.id;
      value = theme.baseStyle;
      _ensureSelectedFontLoaded();
      _syncSelectedLauncherIcon();
    }
    notifyListeners();
    final saved = await _save();
    _editingLibrary = false;
    if (!saved && revision == _revision) {
      _themes = previous;
      _selectedId = selectedId;
      value = style;
      notifyListeners();
    }
    return saved;
  }

  Future<bool> selectPackage(String id) async {
    await load();
    if (!_loaded || _editingLibrary) return false;
    final matches = _themes.where((item) => item.id == id);
    if (matches.isEmpty) return false;
    ++_revision;
    _hasLibraryState = true;
    _selectedId = id;
    value = matches.first.baseStyle;
    _ensureSelectedFontLoaded();
    _syncSelectedLauncherIcon();
    notifyListeners();
    return _save();
  }

  Future<bool> deletePackage(String id) async {
    await load();
    if (!_loaded || _editingLibrary) return false;
    if (!_themes.any((item) => item.id == id)) return false;
    _editingLibrary = true;
    final revision = ++_revision;
    final previous = List<ThemePackage>.of(_themes);
    final selectedId = _selectedId;
    _hasLibraryState = true;
    _themes.removeWhere((item) => item.id == id);
    // Keep the selected package's base presentation as a safe fallback.
    if (_selectedId == id) {
      _selectedId = null;
      _syncSelectedLauncherIcon();
    }
    notifyListeners();
    final saved = await _save();
    _editingLibrary = false;
    if (!saved && revision == _revision) {
      _themes = previous;
      _selectedId = selectedId;
      notifyListeners();
    }
    return saved;
  }

  /// Reloads active theme style and package library from [prefs] (for restore
  /// or snapshot rollback) and notifies listeners immediately.
  Future<void> reloadFromPreferences(SharedPreferences prefs) async {
    await _writes;
    ++_revision;
    final stored = prefs.get(storageKey);
    var nextStyle = stored == null
        ? _missingStyle
        : AppThemeStyle.fromStorage(stored);
    var nextThemes = <ThemePackage>[];
    String? nextSelectedId;
    var hasLibrary = false;
    final snapshot = prefs.get(libraryKey);
    if (snapshot is String) {
      try {
        final decoded = jsonDecode(snapshot);
        if (decoded is Map &&
            decoded['version'] == 1 &&
            decoded['themes'] is List) {
          final ids = <String>{};
          nextThemes = (decoded['themes'] as List)
              .map(ThemePackage.fromJson)
              .whereType<ThemePackage>()
              .where((theme) => ids.add(theme.id))
              .toList();
          hasLibrary = true;
          nextSelectedId = decoded['selectedId'] is String
              ? decoded['selectedId'] as String
              : null;
          ThemePackage? selected;
          for (final theme in nextThemes) {
            if (theme.id == nextSelectedId) {
              selected = theme;
              break;
            }
          }
          if (selected == null) nextSelectedId = null;
          nextStyle =
              selected?.baseStyle ??
              AppThemeStyle.fromStorage(decoded['style'] ?? stored);
        }
      } on FormatException {
        // Keep defaults on malformed JSON.
      }
    }
    _themes = nextThemes;
    _selectedId = nextSelectedId;
    _hasLibraryState = hasLibrary;
    _loaded = true;
    final styleChanged = value != nextStyle;
    value = nextStyle;
    _ensureSelectedFontLoaded();
    _syncSelectedLauncherIcon();
    if (!styleChanged) notifyListeners();
  }

  Future<bool> _save() {
    // Never replace an unread library after a transient startup read failure.
    if (!_loaded) return Future<bool>.value(false);
    final style = value;
    final snapshot = _hasLibraryState
        ? jsonEncode({
            'version': 1,
            'style': style.name,
            'selectedId': _selectedId,
            'themes': _themes.map((theme) => theme.toJson()).toList(),
          })
        : null;
    final saved = _writes.then((_) async {
      try {
        final prefs = await _preferences();
        // The library and active selection commit as one preference value.
        return snapshot == null
            ? await prefs.setString(storageKey, style.name)
            : await prefs.setString(libraryKey, snapshot);
      } catch (_) {
        return false;
      }
    });
    _writes = saved.then<void>((_) {});
    return saved;
  }
}
