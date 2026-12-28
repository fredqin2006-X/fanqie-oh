import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

/// User-selected routing mode between the local Rust core and remote VPS.
enum BackendRouteMode {
  auto('auto', '自动切换（本地优先，远程线路备用）', '自动'),
  localOnly('local_only', '仅本地核心', '仅本地'),
  vpsOnly('vps_only', '仅使用远程线路', '仅远程');

  const BackendRouteMode(this.wire, this.label, this.shortLabel);

  final String wire;
  final String label;
  final String shortLabel;

  static BackendRouteMode fromWire(String? wire) => switch (wire) {
    'local_only' => BackendRouteMode.localOnly,
    'vps_only' => BackendRouteMode.vpsOnly,
    _ => BackendRouteMode.auto,
  };
}

/// Persisted configuration for dual-path VPS fallback routing.
class VpsFallbackConfig {
  const VpsFallbackConfig({
    this.mode = BackendRouteMode.auto,
    this.serverUrl = defaultServerUrl,
    this.failureThreshold = defaultFailureThreshold,
    this.recoveryIntervalSeconds = 60,
  });

  static const String defaultServerUrl = String.fromEnvironment(
    'FQAPP_VPS_DEFAULT_URL',
    defaultValue: 'https://api.tttq.de',
  );

  static const String _builtInHmacSecret = String.fromEnvironment(
    'FQAPP_VPS_HMAC_SECRET',
    defaultValue: '',
  );

  static const int defaultFailureThreshold = 3;
  static const Duration defaultRecoveryInterval = Duration(seconds: 60);

  final BackendRouteMode mode;
  final String serverUrl;
  final int failureThreshold;
  final int recoveryIntervalSeconds;

  Duration get recoveryInterval => Duration(seconds: recoveryIntervalSeconds);

  VpsFallbackConfig copyWith({
    BackendRouteMode? mode,
    String? serverUrl,
    int? failureThreshold,
    int? recoveryIntervalSeconds,
  }) => VpsFallbackConfig(
    mode: mode ?? this.mode,
    serverUrl: serverUrl ?? this.serverUrl,
    failureThreshold: failureThreshold ?? this.failureThreshold,
    recoveryIntervalSeconds:
        recoveryIntervalSeconds ?? this.recoveryIntervalSeconds,
  );

  Map<String, Object> toJson() => {
    'mode': mode.wire,
    'server_url': normalizeUrl(serverUrl),
    'failure_threshold': failureThreshold,
    'recovery_interval_seconds': recoveryIntervalSeconds,
  };

  static VpsFallbackConfig fromJson(Object? raw) {
    if (raw is! Map) return const VpsFallbackConfig();
    final mode = BackendRouteMode.fromWire(raw['mode'] as String?);
    final rawUrl = raw['server_url'];
    final serverUrl = rawUrl is String && validateUrl(rawUrl) == null
        ? normalizeUrl(rawUrl)
        : defaultServerUrl;
    final rawThreshold = raw['failure_threshold'];
    final failureThreshold = rawThreshold is int && rawThreshold >= 1
        ? rawThreshold
        : defaultFailureThreshold;
    final rawRecovery = raw['recovery_interval_seconds'];
    final recoveryIntervalSeconds = rawRecovery is int && rawRecovery >= 5
        ? rawRecovery
        : defaultRecoveryInterval.inSeconds;
    return VpsFallbackConfig(
      mode: mode,
      serverUrl: serverUrl,
      failureThreshold: failureThreshold,
      recoveryIntervalSeconds: recoveryIntervalSeconds,
    );
  }

  /// Trims whitespace and strips any trailing `/` characters.
  static String normalizeUrl(String raw) =>
      raw.trim().replaceFirst(RegExp(r'/+$'), '');

  /// Validates a VPS base URL. Returns an error message, or `null` if valid.
  ///
  /// The base URL must be origin-only (no userinfo, path, query, or fragment).
  /// `https://` is required for remote hosts; `http://` is permitted only for
  /// exact loopback hosts (`localhost` or `127.0.0.1`), matching Android's
  /// `network_security_config.xml`.
  static String? validateUrl(String raw) {
    final input = raw.trim();
    if (input.isEmpty) return '请输入远程线路地址';
    if (RegExp(r'\s').hasMatch(input)) return '地址不能包含空白字符';
    final uri = Uri.tryParse(input);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return '请输入有效的 URL 地址，如 https://api.tttq.de';
    }
    if (uri.userInfo.isNotEmpty || uri.authority.contains('@')) {
      return '地址不能包含账号或密码';
    }
    if (uri.hasQuery || uri.hasFragment) {
      return '地址仅填写协议、域名和可选端口，不能包含查询参数或锚点';
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      return '地址仅填写根域名，不能包含子路径';
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return '请输入有效的主机名';
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      return '端口必须在 1 到 65535 之间';
    }
    if (scheme == 'https') return null;
    if (scheme == 'http') {
      if (host == 'localhost' || host == '127.0.0.1') return null;
      return '仅本机调试（localhost / 127.0.0.1）允许 HTTP，线上必须使用 HTTPS';
    }
    return '仅支持 HTTPS 协议（本机调试允许 HTTP）';
  }

  /// Compares two URLs by normalized scheme, lowercased host, and effective
  /// port (443 for https, 80 for http).
  static bool hasSameOrigin(String a, String b) {
    final ua = Uri.tryParse(normalizeUrl(a));
    final ub = Uri.tryParse(normalizeUrl(b));
    if (ua == null || ub == null) return false;
    final schemeA = ua.scheme.toLowerCase();
    final schemeB = ub.scheme.toLowerCase();
    if (schemeA.isEmpty || schemeA != schemeB) return false;
    final hostA = ua.host.toLowerCase();
    final hostB = ub.host.toLowerCase();
    if (hostA.isEmpty || hostA != hostB) return false;
    return _effectivePort(ua, schemeA) == _effectivePort(ub, schemeB);
  }

  static int _effectivePort(Uri uri, String scheme) {
    if (uri.hasPort) return uri.port;
    if (scheme == 'https') return 443;
    if (scheme == 'http') return 80;
    return 0;
  }

  static bool isDefaultOrigin(String url) =>
      hasSameOrigin(url, defaultServerUrl);

  /// Returns the effective HMAC secret for [serverUrl].
  ///
  /// A non-empty [customSecret] always wins. Otherwise, the build-time secret
  /// is used ONLY when [serverUrl] has the exact same origin as
  /// [defaultServerUrl], so the built-in secret is never sent to a custom host.
  String effectiveSecret(
    String customSecret, {
    @visibleForTesting String? builtInSecretOverride,
  }) {
    final trimmed = customSecret.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (!isDefaultOrigin(serverUrl)) return '';
    return (builtInSecretOverride ?? _builtInHmacSecret).trim();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VpsFallbackConfig &&
          other.mode == mode &&
          normalizeUrl(other.serverUrl) == normalizeUrl(serverUrl) &&
          other.failureThreshold == failureThreshold &&
          other.recoveryIntervalSeconds == recoveryIntervalSeconds;

  @override
  int get hashCode => Object.hash(
    mode,
    normalizeUrl(serverUrl),
    failureThreshold,
    recoveryIntervalSeconds,
  );
}

/// [ValueNotifier] whose value can be staged before a single notification,
/// so two related settings (URL and secret) are never observed mismatched.
class _CoalescedValueNotifier<T> extends ValueNotifier<T> {
  _CoalescedValueNotifier(super.value) : _current = value;

  T _current;

  @override
  T get value => _current;

  @override
  set value(T newValue) {
    if (_current == newValue) return;
    _current = newValue;
    notifyListeners();
  }

  void stage(T newValue) {
    if (_current == newValue) return;
    _current = newValue;
  }

  void flush(T previous) {
    if (_current != previous) notifyListeners();
  }
}

/// Persists VPS fallback routing settings in `SharedPreferences` and stores
/// the optional custom HMAC secret in the platform [SecureKeyStorage].
class VpsFallbackPreferences {
  VpsFallbackPreferences._();

  static final VpsFallbackPreferences instance = VpsFallbackPreferences._();

  static const String prefsKey = 'backend_vps_fallback_v1';
  static const String secretKey = 'vps_fallback_hmac_secret_v1';
  static const String instanceIdKey = 'vps_instance_id_v1';
  static const Duration storageTimeout = Duration(seconds: 2);

  final ValueNotifier<VpsFallbackConfig> config = _CoalescedValueNotifier(
    const VpsFallbackConfig(),
  );
  final ValueNotifier<String> customSecret = _CoalescedValueNotifier('');

  SecureKeyStorage? _secretStorage;
  String? _builtInSecretOverride;
  String _instanceId = '';
  bool _storageInjected = false;
  bool _loaded = false;
  bool _secretLoaded = false;
  bool _hasCustomSecretHint = false;
  Future<String>? _pendingSecretLoad;

  SecureKeyStorage get _storage => _secretStorage ??= defaultSecureKeyStorage();

  /// Whether the persisted preferences indicate a custom secret was saved in
  /// [SecureKeyStorage], so cold start skips unnecessary keystore channel I/O
  /// (and its timeout timer) when no custom secret exists.
  bool get hasCustomSecretHint => _hasCustomSecretHint;

  /// Persistent per-install instance ID sent as `X-FQ-Instance` on every VPS
  /// request and bound into the HMAC canonical string, so the server can
  /// isolate upstream device identity/session and rate-limit per install.
  ///
  /// 32 lowercase hex characters from [Random.secure], persisted under
  /// [instanceIdKey]. Loaded (or generated and persisted) by [loadFrom] and
  /// [save]; if read before either ran, a value is generated in memory and
  /// adopted/persisted by the next load or save instead of being replaced.
  String get instanceId {
    if (!_isValidInstanceId(_instanceId)) {
      _instanceId = _generateInstanceId();
    }
    return _instanceId;
  }

  static bool _isValidInstanceId(String? value) =>
      value != null && RegExp(r'^[0-9a-f]{32}$').hasMatch(value);

  static String _generateInstanceId() {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Adopts the persisted instance ID from [sp], or generates one when none
  /// (or an invalid one) is stored. Returns the ID and whether [sp] still
  /// needs it written back.
  ({String id, bool needsPersist}) _adoptOrGenerateInstanceId(
    SharedPreferences sp,
  ) {
    if (_isValidInstanceId(_instanceId)) {
      return (
        id: _instanceId,
        needsPersist: sp.getString(instanceIdKey) != _instanceId,
      );
    }
    final stored = sp.getString(instanceIdKey);
    if (_isValidInstanceId(stored)) {
      _instanceId = stored!;
      return (id: _instanceId, needsPersist: false);
    }
    _instanceId = _generateInstanceId();
    return (id: _instanceId, needsPersist: true);
  }

  /// Effective HMAC secret for the current configuration.
  String get effectiveSecret =>
      resolveEffectiveSecretForUrl(config.value.serverUrl);

  /// Whether VPS fallback has both a valid base URL and a non-empty secret.
  bool get isVpsReady => isVpsReadyFor(serverUrl: config.value.serverUrl);

  /// Resolves the effective HMAC secret for an arbitrary [serverUrl].
  ///
  /// A null override uses the saved custom key. An explicitly cleared field
  /// ignores it and lets the target origin decide if the built-in key applies.
  String resolveEffectiveSecretForUrl(
    String serverUrl, {
    String? secretOverride,
  }) => VpsFallbackConfig(serverUrl: serverUrl).effectiveSecret(
    secretOverride ?? customSecret.value,
    builtInSecretOverride: _builtInSecretOverride,
  );

  /// Whether [serverUrl] is a valid VPS origin with a usable HMAC secret.
  bool isVpsReadyFor({required String serverUrl, String? secretOverride}) =>
      VpsFallbackConfig.validateUrl(serverUrl) == null &&
      resolveEffectiveSecretForUrl(
        serverUrl,
        secretOverride: secretOverride,
      ).isNotEmpty;

  /// Synchronous hydration during app startup from an already-open
  /// [SharedPreferences] handle.
  void loadFrom(SharedPreferences sp) {
    final instance = _adoptOrGenerateInstanceId(sp);
    if (instance.needsPersist) {
      unawaited(
        sp.setString(instanceIdKey, instance.id).catchError((_) => false),
      );
    }
    final raw = sp.getString(prefsKey);
    if (raw == null || raw.isEmpty) {
      config.value = const VpsFallbackConfig();
      _hasCustomSecretHint = false;
      _loaded = true;
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      config.value = VpsFallbackConfig.fromJson(decoded);
      _hasCustomSecretHint =
          decoded is Map && decoded['has_custom_secret'] == true;
    } catch (error, stack) {
      AppLog.w('backend', '远程线路配置解析失败，已回退默认配置', error: error, stack: stack);
      config.value = const VpsFallbackConfig();
      _hasCustomSecretHint = false;
    }
    _loaded = true;
  }

  /// Loads routing preferences from [SharedPreferences].
  Future<VpsFallbackConfig> load() async {
    final sp = await SharedPreferences.getInstance();
    loadFrom(sp);
    return config.value;
  }

  /// Loads the optional custom HMAC secret from secure storage with a bounded
  /// timeout so startup never hangs on a wedged platform keystore.
  Future<String> loadSecret({bool force = false}) {
    if (!force && !_hasCustomSecretHint && !_storageInjected) {
      customSecret.value = '';
      _secretLoaded = true;
      return Future.value('');
    }
    final pending = _pendingSecretLoad;
    if (pending != null) return pending;
    late final Future<String> operation;
    operation = _loadSecretInternal().whenComplete(() {
      if (identical(_pendingSecretLoad, operation)) {
        _pendingSecretLoad = null;
      }
    });
    _pendingSecretLoad = operation;
    return operation;
  }

  Future<String> _loadSecretInternal() async {
    try {
      final stored = await _storage.read(secretKey).timeout(storageTimeout);
      final trimmed = (stored ?? '').trim();
      customSecret.value = trimmed;
      _secretLoaded = true;
      return trimmed;
    } catch (error, stack) {
      AppLog.w(
        'backend',
        '读取远程线路的 HMAC 密钥失败，已降级为空',
        error: error,
        stack: stack,
      );
      return customSecret.value;
    }
  }

  /// Ensures both routing preferences and the secure secret have been loaded
  /// at least once.
  Future<void> ensureLoaded() async {
    if (!_loaded) {
      try {
        await load();
      } catch (error, stack) {
        AppLog.w('backend', '加载远程线路配置失败', error: error, stack: stack);
      }
    }
    if (!_secretLoaded) {
      await loadSecret();
    }
  }

  /// Validates and persists [next] (and optionally [customSecret]).
  Future<void> save(VpsFallbackConfig next, {String? customSecret}) async {
    final normalizedUrl = VpsFallbackConfig.normalizeUrl(next.serverUrl);
    final urlError = VpsFallbackConfig.validateUrl(normalizedUrl);
    if (urlError != null) {
      throw FormatException(urlError);
    }
    final sanitized = VpsFallbackConfig(
      mode: next.mode,
      serverUrl: normalizedUrl,
      failureThreshold: next.failureThreshold < 1 ? 1 : next.failureThreshold,
      recoveryIntervalSeconds: next.recoveryIntervalSeconds < 5
          ? 5
          : next.recoveryIntervalSeconds,
    );

    final sp = await SharedPreferences.getInstance();
    final trimmedSecret = customSecret?.trim();
    // Persist the secret first: if SecureKeyStorage fails, neither
    // SharedPreferences nor the in-memory notifiers may be touched.
    if (trimmedSecret != null) {
      if (trimmedSecret.isEmpty) {
        await _storage.delete(secretKey).timeout(storageTimeout);
      } else {
        await _storage.write(secretKey, trimmedSecret).timeout(storageTimeout);
      }
    }
    final nextHasSecret = trimmedSecret != null
        ? trimmedSecret.isNotEmpty
        : (_hasCustomSecretHint || this.customSecret.value.isNotEmpty);
    final payload = <String, Object>{
      ...sanitized.toJson(),
      'has_custom_secret': nextHasSecret,
    };
    final wrote = await sp.setString(prefsKey, jsonEncode(payload));
    if (!wrote) {
      throw StateError('远程线路配置保存失败，请重试');
    }
    // Best effort: the config above is already persisted, so a failed
    // instance-ID write must not fail the save; the in-memory ID is kept
    // and retried on the next load/save.
    final instance = _adoptOrGenerateInstanceId(sp);
    if (instance.needsPersist) {
      await sp.setString(instanceIdKey, instance.id);
    }

    // Both stores succeeded: stage both values before notifying listeners so
    // no observer can see a mismatched URL and HMAC secret.
    final configNotifier = config as _CoalescedValueNotifier<VpsFallbackConfig>;
    final secretNotifier = this.customSecret as _CoalescedValueNotifier<String>;
    final previousConfig = config.value;
    final previousSecret = secretNotifier.value;
    if (trimmedSecret != null) {
      secretNotifier.stage(trimmedSecret);
      _secretLoaded = true;
    }
    _hasCustomSecretHint = nextHasSecret;
    configNotifier.stage(sanitized);
    _loaded = true;
    if (trimmedSecret != null) secretNotifier.flush(previousSecret);
    configNotifier.flush(previousConfig);
  }

  @visibleForTesting
  void resetForTest({
    SecureKeyStorage? secretStorage,
    String? builtInSecretOverride,
  }) {
    _secretStorage = secretStorage;
    _builtInSecretOverride = builtInSecretOverride;
    _instanceId = '';
    _storageInjected = secretStorage != null;
    _loaded = false;
    _secretLoaded = false;
    _hasCustomSecretHint = false;
    _pendingSecretLoad = null;
    config.value = const VpsFallbackConfig();
    customSecret.value = '';
  }
}
