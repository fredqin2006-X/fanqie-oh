import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';
import 'reader_content_config.dart';

/// Persisted locale selection. Existing installations without a saved value
/// keep Simplified Chinese (`zhCN`) as the backward-compatible default.
enum AppLocalePreference {
  zhCN('zh_CN'),
  zhTW('zh_TW'),
  enUS('en_US'),
  system('system');

  const AppLocalePreference(this.storageValue);

  final String storageValue;

  static AppLocalePreference fromStorage(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return AppLocalePreference.zhCN;
  }
}

class AppLocaleService {
  AppLocaleService._();

  static final AppLocaleService instance = AppLocaleService._();
  static const String _storageKey = 'app_locale_preference_v1';
  static const int _maxCacheEntries = 4096;

  final ValueNotifier<AppLocalePreference> preference =
      ValueNotifier<AppLocalePreference>(AppLocalePreference.zhCN);

  /// Bumped once the S2T dictionary finishes loading so any UI rendered before
  /// the dictionary became ready can re-convert immediately.
  final ValueNotifier<int> dictionaryRevision = ValueNotifier<int>(0);

  final Map<String, String> _s2tCache = <String, String>{};
  Future<void>? _dictionaryLoadFuture;
  Locale? _resolvedSystemLocale;

  bool _loaded = false;
  Future<void>? _loading;

  /// Effective locale currently active across the app.
  Locale get effectiveLocale => switch (preference.value) {
    AppLocalePreference.zhCN => const Locale('zh', 'CN'),
    AppLocalePreference.zhTW => AppLocalizations.traditionalChineseLocale,
    AppLocalePreference.enUS => const Locale('en', 'US'),
    AppLocalePreference.system =>
      _resolvedSystemLocale ?? _resolveDeviceLocale(_platformDeviceLocale),
  };

  Locale? get _platformDeviceLocale {
    try {
      return WidgetsBinding.instance.platformDispatcher.locale;
    } catch (_) {
      return null;
    }
  }

  /// Whether Traditional Chinese UI rendering is currently active.
  bool get isTraditionalChinese =>
      AppLocalizations.isTraditionalChineseLocale(effectiveLocale);

  /// Synchronous startup initialization from an already-loaded [SharedPreferences].
  void loadFrom(SharedPreferences prefs) {
    final next = AppLocalePreference.fromStorage(prefs.getString(_storageKey));
    preference.value = next;
    _loaded = true;
    if (isTraditionalChinese && !ReaderChineseConverter.isLoaded) {
      unawaited(ensureDictionaryLoaded());
    }
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final next = AppLocalePreference.fromStorage(
        prefs.getString(_storageKey),
      );
      preference.value = next;
      _loaded = true;
      if (isTraditionalChinese && !ReaderChineseConverter.isLoaded) {
        unawaited(ensureDictionaryLoaded());
      }
    } catch (_) {
      preference.value = AppLocalePreference.zhCN;
    } finally {
      _loading = null;
    }
  }

  /// Ensures [ReaderChineseConverter] is loaded and notifies listeners once
  /// ready. Safe to call concurrently.
  Future<void> ensureDictionaryLoaded() {
    if (ReaderChineseConverter.isLoaded) return Future<void>.value();
    return _dictionaryLoadFuture ??= ReaderChineseConverter.load()
        .then((_) {
          _s2tCache.clear();
          dictionaryRevision.value++;
        })
        .catchError((Object _) {})
        .whenComplete(() {
          _dictionaryLoadFuture = null;
        });
  }

  Future<void> select(
    AppLocalePreference next, {
    bool syncReaderConverter = true,
  }) async {
    preference.value = next;
    _loaded = true;
    if (isTraditionalChinese && !ReaderChineseConverter.isLoaded) {
      unawaited(ensureDictionaryLoaded());
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, next.storageValue);
    } catch (_) {
      // Keep in-memory selection active even if storage is unavailable.
    }
    if (syncReaderConverter) {
      await _syncReaderConverter();
    }
  }

  Future<void> _syncReaderConverter() async {
    try {
      final currentMode = ReaderContentConfig.global.integer(
        'chineseConverterType',
      );
      final targetLocale = effectiveLocale;
      if (AppLocalizations.isTraditionalChineseLocale(targetLocale) &&
          currentMode == 0) {
        await ReaderContentConfig.saveGlobal({'chineseConverterType': 2});
      } else if (targetLocale.languageCode == 'zh' &&
          !AppLocalizations.isTraditionalChineseLocale(targetLocale) &&
          currentMode == 2) {
        await ReaderContentConfig.saveGlobal({'chineseConverterType': 0});
      }
    } catch (_) {
      // Reader preference sync is best-effort and must not block UI language.
    }
  }

  /// Returns an explicit [Locale] for `MaterialApp.locale`, or `null` when
  /// following the system locale (resolved via [resolveLocale]).
  Locale? get materialLocale => switch (preference.value) {
    AppLocalePreference.zhCN => const Locale('zh', 'CN'),
    AppLocalePreference.zhTW => AppLocalizations.traditionalChineseLocale,
    AppLocalePreference.enUS => const Locale('en', 'US'),
    AppLocalePreference.system => null,
  };

  static Locale _resolveDeviceLocale(Locale? deviceLocale) {
    if (deviceLocale != null &&
        deviceLocale.languageCode.toLowerCase() == 'en') {
      return const Locale('en', 'US');
    }
    if (AppLocalizations.isTraditionalChineseLocale(deviceLocale)) {
      return AppLocalizations.traditionalChineseLocale;
    }
    return const Locale('zh', 'CN');
  }

  /// Deterministic locale resolution for [MaterialApp.localeResolutionCallback].
  /// Any unsupported locale safely falls back to Simplified Chinese.
  static Locale resolveLocale(
    Locale? deviceLocale,
    Iterable<Locale> supportedLocales,
  ) {
    final resolved = _resolveDeviceLocale(deviceLocale);
    instance._resolvedSystemLocale = resolved;
    if (instance.preference.value == AppLocalePreference.system &&
        AppLocalizations.isTraditionalChineseLocale(resolved) &&
        !ReaderChineseConverter.isLoaded) {
      unawaited(instance.ensureDictionaryLoaded());
    }
    return resolved;
  }

  /// Converts [text] to Traditional Chinese when Traditional Chinese is active.
  String convert(String text) {
    if (!isTraditionalChinese || text.isEmpty || !_mayContainCjk(text)) {
      return text;
    }
    final cached = _s2tCache[text];
    if (cached != null) return cached;
    if (!ReaderChineseConverter.isLoaded) return text;

    final converted = ReaderChineseConverter.convert(text, 2);
    if (_s2tCache.length >= _maxCacheEntries) {
      _s2tCache.clear();
    }
    _s2tCache[text] = converted;
    return converted;
  }

  /// Recursively converts [TextSpan] nodes in [span] to Traditional Chinese
  /// while preserving styles, gesture recognizers, mouse cursors, and
  /// [WidgetSpan] children. Returns the exact [span] instance when unchanged.
  InlineSpan convertSpan(InlineSpan span) {
    if (!isTraditionalChinese || !ReaderChineseConverter.isLoaded) return span;
    if (span is! TextSpan) return span;

    final oldText = span.text;
    final newText = oldText == null ? null : convert(oldText);
    final oldSemantics = span.semanticsLabel;
    final newSemantics = oldSemantics == null ? null : convert(oldSemantics);

    var changed = newText != oldText || newSemantics != oldSemantics;
    List<InlineSpan>? newChildren;
    final oldChildren = span.children;
    if (oldChildren != null && oldChildren.isNotEmpty) {
      for (var i = 0; i < oldChildren.length; i++) {
        final child = oldChildren[i];
        final convertedChild = convertSpan(child);
        if (!identical(convertedChild, child)) {
          newChildren ??= List<InlineSpan>.of(oldChildren);
          newChildren[i] = convertedChild;
          changed = true;
        }
      }
    }

    if (!changed) return span;

    return TextSpan(
      text: newText,
      children: newChildren ?? oldChildren,
      style: span.style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      onEnter: span.onEnter,
      onExit: span.onExit,
      semanticsLabel: newSemantics,
      locale: span.locale,
      spellOut: span.spellOut,
    );
  }

  /// Returns whether [source] matches [lowerQuery] in either its original
  /// Simplified form or its Traditional Chinese form.
  bool matchesQuery(String source, String lowerQuery) {
    if (source.toLowerCase().contains(lowerQuery)) return true;
    if (!ReaderChineseConverter.isLoaded) return false;
    final traditional = ReaderChineseConverter.convert(source, 2).toLowerCase();
    if (traditional.contains(lowerQuery)) return true;
    final simplifiedQuery = ReaderChineseConverter.convert(
      lowerQuery,
      1,
    ).toLowerCase();
    return source.toLowerCase().contains(simplifiedQuery);
  }

  static bool _mayContainCjk(String text) {
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) >= 0x2E80) return true;
    }
    return false;
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    _resolvedSystemLocale = null;
    _dictionaryLoadFuture = null;
    _s2tCache.clear();
    dictionaryRevision.value = 0;
    preference.value = AppLocalePreference.zhCN;
  }
}
