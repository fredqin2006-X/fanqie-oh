import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/legado_book_source.dart';

/// Persistent store for Legado JSON book sources plus per-source isolated
/// cookies, login headers, and custom variables.
///
/// Completely isolated from the host app's Fanqie account login state,
/// bookshelf, reading history, and chapter cache.
class LegadoSourceStore extends ChangeNotifier {
  LegadoSourceStore._();

  static final LegadoSourceStore instance = LegadoSourceStore._();

  static const _sourcesPrefsKey = 'fq_legado_book_sources_v1';
  static const _activeSourcePrefsKey = 'fq_legado_active_source_url_v1';
  static const _cookiesPrefsPrefix = 'fq_legado_cookies_v1_';
  static const _loginHeaderPrefsPrefix = 'fq_legado_login_header_v1_';
  static const _variablePrefsPrefix = 'fq_legado_variable_v1_';

  final List<LegadoBookSource> _sources = [];
  final Map<String, LegadoSourceCheckResult> _checkResults = {};
  final Map<String, Map<String, String>> _cookieCache = {};
  final Map<String, String> _loginHeaderCache = {};
  final Map<String, String> _variableCache = {};

  String? _activeSourceUrl;
  bool _initialized = false;
  Future<void>? _initFuture;

  @visibleForTesting
  Future<SharedPreferences> Function()? preferencesProviderForTest;

  Future<SharedPreferences> _getPrefs() =>
      (preferencesProviderForTest ?? SharedPreferences.getInstance)();

  List<LegadoBookSource> get sources => List.unmodifiable(_sources);

  List<LegadoBookSource> get enabledSources =>
      _sources.where((s) => s.enabled).toList(growable: false);

  String? get activeSourceUrl => _activeSourceUrl;

  LegadoBookSource? get activeSource {
    final url = _activeSourceUrl;
    if (url == null || url.isEmpty) return null;
    for (final s in _sources) {
      if (s.bookSourceUrl == url && s.enabled) return s;
    }
    return null;
  }

  /// All distinct group names across imported sources, sorted alphabetically.
  List<String> get allGroups {
    final set = <String>{};
    for (final s in _sources) {
      set.addAll(s.groups);
    }
    final list = set.toList()..sort();
    return list;
  }

  LegadoSourceCheckResult? checkResultOf(String sourceUrl) =>
      _checkResults[sourceUrl];

  LegadoBookSource? findByUrl(String sourceUrl) {
    for (final s in _sources) {
      if (s.bookSourceUrl == sourceUrl) return s;
    }
    return null;
  }

  LegadoBookSource? findByKey(String sourceKey) {
    for (final s in _sources) {
      if (s.sourceKey == sourceKey) return s;
    }
    return null;
  }

  Future<void> init() {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _init().whenComplete(() => _initFuture = null);
  }

  Future<void> _init() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_sourcesPrefsKey);
    _activeSourceUrl = prefs.getString(_activeSourcePrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final parsed = LegadoBookSource.parseJsonText(raw);
        _sources
          ..clear()
          ..addAll(parsed);
      } catch (_) {
        // Keep empty list if corrupt rather than crashing startup.
      }
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> _saveSources() async {
    final prefs = await _getPrefs();
    final encoded = jsonEncode(
      _sources.map((s) => s.toJson()).toList(growable: false),
    );
    await prefs.setString(_sourcesPrefsKey, encoded);
  }

  /// Insert or update sources keyed by [LegadoBookSource.bookSourceUrl].
  /// Returns `(addedCount, updatedCount)`.
  Future<({int added, int updated})> upsertAll(
    List<LegadoBookSource> incoming,
  ) async {
    await init();
    var added = 0;
    var updated = 0;
    for (final src in incoming) {
      final idx = _sources.indexWhere(
        (e) => e.bookSourceUrl == src.bookSourceUrl,
      );
      if (idx >= 0) {
        _sources[idx] = src;
        updated++;
      } else {
        _sources.add(src);
        added++;
      }
    }
    await _saveSources();
    notifyListeners();
    return (added: added, updated: updated);
  }

  Future<void> setEnabled(String sourceUrl, bool enabled) async {
    await init();
    final idx = _sources.indexWhere((e) => e.bookSourceUrl == sourceUrl);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith(enabled: enabled);
    if (!enabled && _activeSourceUrl == sourceUrl) {
      _activeSourceUrl = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_activeSourcePrefsKey);
    }
    await _saveSources();
    notifyListeners();
  }

  Future<void> setGroup(String sourceUrl, String group) async {
    await init();
    final idx = _sources.indexWhere((e) => e.bookSourceUrl == sourceUrl);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith(bookSourceGroup: group.trim());
    await _saveSources();
    notifyListeners();
  }

  Future<void> remove(String sourceUrl) async {
    await init();
    final existing = findByUrl(sourceUrl);
    _sources.removeWhere((e) => e.bookSourceUrl == sourceUrl);
    _checkResults.remove(sourceUrl);
    if (_activeSourceUrl == sourceUrl) {
      _activeSourceUrl = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_activeSourcePrefsKey);
    }
    if (existing != null) {
      await clearSourceSession(existing.sourceKey);
    }
    await _saveSources();
    notifyListeners();
  }

  Future<int> removeAll(Iterable<String> sourceUrls) async {
    await init();
    final set = sourceUrls.toSet();
    final targets = _sources
        .where((s) => set.contains(s.bookSourceUrl))
        .toList(growable: false);
    if (targets.isEmpty) return 0;
    _sources.removeWhere((s) => set.contains(s.bookSourceUrl));
    for (final s in targets) {
      _checkResults.remove(s.bookSourceUrl);
      await clearSourceSession(s.sourceKey);
    }
    if (_activeSourceUrl != null && set.contains(_activeSourceUrl)) {
      _activeSourceUrl = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_activeSourcePrefsKey);
    }
    await _saveSources();
    notifyListeners();
    return targets.length;
  }

  Future<void> setActiveSource(String? sourceUrl) async {
    await init();
    final norm = (sourceUrl == null || sourceUrl.trim().isEmpty)
        ? null
        : sourceUrl.trim();
    if (norm != null) {
      final found = findByUrl(norm);
      if (found == null || !found.enabled) {
        throw StateError('该 Legado 书源未安装或未启用');
      }
    }
    if (_activeSourceUrl == norm) return;
    _activeSourceUrl = norm;
    final prefs = await SharedPreferences.getInstance();
    if (norm == null) {
      await prefs.remove(_activeSourcePrefsKey);
    } else {
      await prefs.setString(_activeSourcePrefsKey, norm);
    }
    notifyListeners();
  }

  Future<void> recordCheckResult(LegadoSourceCheckResult result) async {
    _checkResults[result.sourceUrl] = result;
    final idx = _sources.indexWhere((s) => s.bookSourceUrl == result.sourceUrl);
    if (idx >= 0) {
      _sources[idx] = _sources[idx].copyWith(
        respondTime: result.ok ? result.elapsedMs : 180000,
      );
      await _saveSources();
    }
    notifyListeners();
  }

  /// Disable all sources whose latest check result failed, appending `失效`
  /// group tag so the user can inspect or batch-remove them cleanly.
  Future<int> disableFailedSources() async {
    await init();
    var count = 0;
    for (var i = 0; i < _sources.length; i++) {
      final src = _sources[i];
      final res = _checkResults[src.bookSourceUrl];
      if (res != null && !res.ok && src.enabled) {
        final groups = src.groups.toList();
        if (!groups.contains('失效')) groups.add('失效');
        _sources[i] = src.copyWith(
          enabled: false,
          bookSourceGroup: groups.join(','),
        );
        if (_activeSourceUrl == src.bookSourceUrl) {
          _activeSourceUrl = null;
        }
        count++;
      }
    }
    if (count > 0) {
      final prefs = await SharedPreferences.getInstance();
      if (_activeSourceUrl == null) {
        await prefs.remove(_activeSourcePrefsKey);
      }
      await _saveSources();
      notifyListeners();
    }
    return count;
  }

  // ── Per-source isolated cookie jar, login headers, and variables ───────────

  Future<Map<String, String>> _loadCookies(String sourceKey) async {
    final cached = _cookieCache[sourceKey];
    if (cached != null) return cached;
    try {
      final prefs = await _getPrefs();
      final raw = prefs.getString('$_cookiesPrefsPrefix$sourceKey');
      final map = <String, String>{};
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            decoded.forEach((k, v) => map[k.toString()] = v.toString());
          }
        } catch (_) {}
      }
      _cookieCache[sourceKey] = map;
      return map;
    } catch (_) {
      // Optional per-source cookie state failure must degrade to empty instead
      // of crashing source requests or poisoning the in-memory cache.
      return <String, String>{};
    }
  }

  Future<String> getCookieHeader(String sourceKey, {String? key}) async {
    final cookies = await _loadCookies(sourceKey);
    if (key != null && key.isNotEmpty) {
      return cookies[key] ?? '';
    }
    return cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// Synchronous snapshot of loaded cookies for JS `cookie.getCookie(...)`.
  String getCookieHeaderSync(String sourceKey, {String? key}) {
    final cookies = _cookieCache[sourceKey] ?? const <String, String>{};
    if (key != null && key.isNotEmpty) {
      return cookies[key] ?? '';
    }
    return cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  Future<void> mergeCookiesFromHeader(
    String sourceKey,
    String cookieHeader,
  ) async {
    final cookies = await _loadCookies(sourceKey);
    for (final part in cookieHeader.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final k = part.substring(0, eq).trim();
      final v = part.substring(eq + 1).trim();
      final lower = k.toLowerCase();
      if (lower == 'path' ||
          lower == 'domain' ||
          lower == 'expires' ||
          lower == 'max-age' ||
          lower == 'samesite' ||
          lower == 'secure' ||
          lower == 'httponly') {
        continue;
      }
      if (k.isNotEmpty) {
        cookies[k] = v;
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$_cookiesPrefsPrefix$sourceKey',
      jsonEncode(cookies),
    );
  }

  void setCookieSync(String sourceKey, String cookieHeader) {
    final cookies = _cookieCache.putIfAbsent(sourceKey, () => {});
    for (final part in cookieHeader.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final k = part.substring(0, eq).trim();
      final v = part.substring(eq + 1).trim();
      if (k.isNotEmpty) cookies[k] = v;
    }
    SharedPreferences.getInstance().then((prefs) {
      prefs.setString('$_cookiesPrefsPrefix$sourceKey', jsonEncode(cookies));
    });
  }

  Future<void> removeCookies(String sourceKey) async {
    _cookieCache.remove(sourceKey);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_cookiesPrefsPrefix$sourceKey');
  }

  Future<String> getLoginHeader(String sourceKey) async {
    final cached = _loginHeaderCache[sourceKey];
    if (cached != null) return cached;
    try {
      final prefs = await _getPrefs();
      final val = prefs.getString('$_loginHeaderPrefsPrefix$sourceKey') ?? '';
      _loginHeaderCache[sourceKey] = val;
      return val;
    } catch (_) {
      return '';
    }
  }

  String getLoginHeaderSync(String sourceKey) =>
      _loginHeaderCache[sourceKey] ?? '';

  Future<void> putLoginHeader(String sourceKey, String headerJson) async {
    _loginHeaderCache[sourceKey] = headerJson;
    final prefs = await _getPrefs();
    await prefs.setString('$_loginHeaderPrefsPrefix$sourceKey', headerJson);
  }

  Future<String> getSourceVariable(String sourceKey) async {
    final cached = _variableCache[sourceKey];
    if (cached != null) return cached;
    try {
      final prefs = await _getPrefs();
      final val = prefs.getString('$_variablePrefsPrefix$sourceKey') ?? '';
      _variableCache[sourceKey] = val;
      return val;
    } catch (_) {
      return '';
    }
  }

  String getSourceVariableSync(String sourceKey) =>
      _variableCache[sourceKey] ?? '';

  Future<void> setSourceVariable(String sourceKey, String value) async {
    _variableCache[sourceKey] = value;
    final prefs = await _getPrefs();
    await prefs.setString('$_variablePrefsPrefix$sourceKey', value);
  }

  /// Hydrate per-source cookies, login headers, and variables into memory
  /// before executing JS rules synchronously. Optional state failures degrade
  /// cleanly per field so one unreadable key never aborts JS evaluation.
  Future<void> hydrateSourceSession(
    String sourceKey, {
    bool loadCookies = true,
  }) async {
    if (loadCookies) {
      try {
        await _loadCookies(sourceKey);
      } catch (_) {}
    }
    try {
      await getLoginHeader(sourceKey);
    } catch (_) {}
    try {
      await getSourceVariable(sourceKey);
    } catch (_) {}
  }

  /// Clear all isolated cookies, login headers, and custom variables for a
  /// single Legado book source. Never touches any other source or host login.
  Future<void> clearSourceSession(String sourceKey) async {
    _cookieCache.remove(sourceKey);
    _loginHeaderCache.remove(sourceKey);
    _variableCache.remove(sourceKey);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_cookiesPrefsPrefix$sourceKey');
    await prefs.remove('$_loginHeaderPrefsPrefix$sourceKey');
    await prefs.remove('$_variablePrefsPrefix$sourceKey');
  }

  @visibleForTesting
  void resetForTest() {
    _sources.clear();
    _checkResults.clear();
    _cookieCache.clear();
    _loginHeaderCache.clear();
    _variableCache.clear();
    _activeSourceUrl = null;
    _initialized = false;
    _initFuture = null;
    preferencesProviderForTest = null;
  }
}
