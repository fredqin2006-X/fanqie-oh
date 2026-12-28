import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_channel.dart';

/// Persisted book export folder selection.
///
/// When [uri] is null or empty, exports go to the platform's default Downloads
/// folder. On Android a custom [uri] is a persisted SAF tree URI; on desktop it
/// is a filesystem directory path.
@immutable
class ExportDirectorySelection {
  const ExportDirectorySelection({this.uri, this.displayPath});

  static const defaultDirectory = ExportDirectorySelection();

  final String? uri;
  final String? displayPath;

  bool get isCustom => uri != null && uri!.trim().isNotEmpty;

  String label({String? defaultPath}) {
    if (isCustom) {
      final shown = displayPath?.trim();
      if (shown != null && shown.isNotEmpty) return shown;
      return uri!.trim();
    }
    final resolved = defaultPath?.trim();
    if (resolved != null && resolved.isNotEmpty) {
      return '默认下载目录（$resolved）';
    }
    return '默认下载目录（Download）';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExportDirectorySelection &&
          other.uri == uri &&
          other.displayPath == displayPath;

  @override
  int get hashCode => Object.hash(uri, displayPath);
}

/// Remembers the user's chosen book export folder across app restarts.
///
/// Intentionally excluded from `portableSettingsAllowlist` because SAF tree
/// URIs and filesystem paths are device-local.
class ExportDirectoryPreferences {
  ExportDirectoryPreferences._();

  static final ExportDirectoryPreferences instance =
      ExportDirectoryPreferences._();

  static const _channel = AppMethodChannel('fqapp/downloads');
  static const _uriKey = 'book_export_directory_uri';
  static const _displayKey = 'book_export_directory_display';

  final ValueNotifier<ExportDirectorySelection> notifier =
      ValueNotifier<ExportDirectorySelection>(
        ExportDirectorySelection.defaultDirectory,
      );

  bool _loaded = false;
  Future<void>? _loading;

  ExportDirectorySelection get value => notifier.value;

  Future<void> load() async {
    if (_loaded) return;
    await (_loading ??= _readFromPrefs());
  }

  Future<void> reload() async {
    _loaded = false;
    _loading = null;
    await load();
  }

  Future<void> _readFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uri = prefs.getString(_uriKey)?.trim();
      final display = prefs.getString(_displayKey)?.trim();
      if (uri != null && uri.isNotEmpty) {
        notifier.value = ExportDirectorySelection(
          uri: uri,
          displayPath: (display != null && display.isNotEmpty) ? display : uri,
        );
      } else {
        notifier.value = ExportDirectorySelection.defaultDirectory;
      }
      _loaded = true;
    } finally {
      _loading = null;
    }
  }

  Future<void> setCustomDirectory({
    required String uri,
    required String displayPath,
  }) async {
    final trimmedUri = uri.trim();
    final trimmedDisplay = displayPath.trim();
    if (trimmedUri.isEmpty) {
      await resetToDefault();
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final previousUri = notifier.value.uri ?? prefs.getString(_uriKey)?.trim();
    final next = ExportDirectorySelection(
      uri: trimmedUri,
      displayPath: trimmedDisplay.isNotEmpty ? trimmedDisplay : trimmedUri,
    );
    await prefs.setString(_uriKey, next.uri!);
    await prefs.setString(_displayKey, next.displayPath!);
    notifier.value = next;
    _loaded = true;
    if (previousUri != null &&
        previousUri.isNotEmpty &&
        previousUri != trimmedUri) {
      await _releaseUriBestEffort(previousUri);
    }
  }

  Future<void> resetToDefault() async {
    final prefs = await SharedPreferences.getInstance();
    final previousUri = notifier.value.uri ?? prefs.getString(_uriKey)?.trim();
    await prefs.remove(_uriKey);
    await prefs.remove(_displayKey);
    notifier.value = ExportDirectorySelection.defaultDirectory;
    _loaded = true;
    if (previousUri != null && previousUri.isNotEmpty) {
      await _releaseUriBestEffort(previousUri);
    }
  }

  /// Opens the platform directory picker (SAF on Android, folder picker on
  /// desktop). Use remember=false for a session-only sandbox grant.
  ///
  /// Returns the saved selection, or `null` if the user cancelled.
  Future<ExportDirectorySelection?> pickAndSaveCustomDirectory({
    bool remember = true,
  }) async {
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>(
        'pickExportDirectory',
      );
    } on MissingPluginException {
      return null;
    }
    if (result == null) return null;
    final uri = (result['uri'] as String?)?.trim();
    if (uri == null || uri.isEmpty) return null;
    final displayPath = (result['displayPath'] as String?)?.trim() ?? uri;
    if (!remember) {
      return ExportDirectorySelection(uri: uri, displayPath: displayPath);
    }
    await setCustomDirectory(uri: uri, displayPath: displayPath);
    return value;
  }

  /// Resolves the platform's default Downloads directory display path.
  static Future<String?> defaultDirectoryDisplay() async {
    try {
      final path = await _channel.invokeMethod<String>(
        'getDefaultExportDirectory',
      );
      final trimmed = path?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> _releaseUriBestEffort(String uri) async {
    try {
      await _channel.invokeMethod<void>('releaseExportDirectory', {'uri': uri});
    } on PlatformException {
      // Best-effort cleanup; ignore on platforms that don't track URI grants.
    } on MissingPluginException {
      // Ignore in tests or unsupported platforms.
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    notifier.value = ExportDirectorySelection.defaultDirectory;
  }
}
