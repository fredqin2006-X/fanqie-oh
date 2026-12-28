import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'drama_feature_preferences.dart';

/// Root tab shown when the app starts.
enum StartupPage {
  home('home', '首页', 0),
  shelf('shelf', '书架', 2),
  drama('drama', '短剧', 1);

  const StartupPage(this.storageName, this.label, this.tabIndex);

  final String storageName;
  final String label;
  final int tabIndex;

  /// Parses persisted values tolerantly so old or malformed preferences never
  /// block startup.
  static StartupPage fromStorage(Object? raw) {
    if (raw is int) {
      return switch (raw) {
        1 => StartupPage.drama,
        2 => StartupPage.shelf,
        _ => StartupPage.home,
      };
    }
    if (raw is String) {
      return switch (raw.trim().toLowerCase()) {
        'shelf' || 'bookshelf' || 'library' || '2' => StartupPage.shelf,
        'drama' || 'video' || '1' => StartupPage.drama,
        _ => StartupPage.home,
      };
    }
    return StartupPage.home;
  }
}

/// Startup navigation preferences: default root tab and cold-start auto-resume.
class StartupPreferences {
  StartupPreferences._();

  static final instance = StartupPreferences._();
  static const defaultPageKey = 'startup_default_page';
  static const autoOpenLastReadKey = 'startup_auto_open_last_read';

  final ValueNotifier<StartupPage> defaultPage = ValueNotifier(
    StartupPage.home,
  );
  final ValueNotifier<bool> autoOpenLastRead = ValueNotifier(false);

  /// Loads preferences synchronously from an already-opened [SharedPreferences]
  /// instance. Never throws on missing or wrong-typed legacy values.
  void load(SharedPreferences preferences) {
    defaultPage.value = StartupPage.fromStorage(
      preferences.get(defaultPageKey),
    );
    final rawAutoOpen = preferences.get(autoOpenLastReadKey);
    autoOpenLastRead.value = rawAutoOpen is bool ? rawAutoOpen : false;
  }

  /// Resolves the effective startup page. Whenever the configured entry is
  /// hidden (for example, `drama` when short drama is disabled), falls back to
  /// [StartupPage.shelf] (书架).
  StartupPage resolveDefaultPage({
    StartupPage? preferred,
    bool? dramaEnabled,
    bool Function(StartupPage page)? isEntryVisible,
  }) {
    final target = preferred ?? defaultPage.value;
    final visible = isEntryVisible != null
        ? isEntryVisible(target)
        : target != StartupPage.drama ||
              (dramaEnabled ?? DramaFeaturePreferences.visible);
    return visible ? target : StartupPage.shelf;
  }

  Future<void> setDefaultPage(StartupPage page) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setString(defaultPageKey, page.storageName)) {
      throw StateError('Could not save startup default page preference');
    }
    defaultPage.value = page;
  }

  Future<void> setAutoOpenLastRead(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setBool(autoOpenLastReadKey, enabled)) {
      throw StateError('Could not save auto-open last read preference');
    }
    autoOpenLastRead.value = enabled;
  }

  @visibleForTesting
  void resetForTest() {
    defaultPage.value = StartupPage.home;
    autoOpenLastRead.value = false;
  }
}
