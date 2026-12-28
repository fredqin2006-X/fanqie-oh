import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'app_log.dart';
import 'backend_transport.dart';
import 'vps_backend_transport.dart';
import 'vps_fallback_preferences.dart';

/// Which backend path is currently active for business requests.
enum ActiveBackendRoute { local, vps }

/// Observable snapshot of [FailoverBackendTransport]'s routing state.
class BackendRouteSnapshot {
  const BackendRouteSnapshot({
    required this.mode,
    required this.activeRoute,
    required this.consecutiveLocalFailures,
    required this.failureThreshold,
    required this.vpsConfigured,
    required this.localAvailable,
    required this.halfOpenProbing,
    this.lastFailureReason,
    this.lastSwitchAt,
    this.lastRecoveryProbeAt,
  });

  final BackendRouteMode mode;
  final ActiveBackendRoute activeRoute;
  final int consecutiveLocalFailures;
  final int failureThreshold;
  final String? lastFailureReason;
  final DateTime? lastSwitchAt;
  final DateTime? lastRecoveryProbeAt;
  final bool vpsConfigured;
  final bool localAvailable;
  final bool halfOpenProbing;

  /// Compact status label for settings list trailing text.
  String get summaryLabel => switch (mode) {
    BackendRouteMode.localOnly => '仅本地',
    BackendRouteMode.vpsOnly => '仅远程',
    BackendRouteMode.auto =>
      activeRoute == ActiveBackendRoute.vps ? '自动 · 远程' : '自动 · 本地',
  };

  static const Object _unset = Object();

  BackendRouteSnapshot copyWith({
    BackendRouteMode? mode,
    ActiveBackendRoute? activeRoute,
    int? consecutiveLocalFailures,
    int? failureThreshold,
    Object? lastFailureReason = _unset,
    Object? lastSwitchAt = _unset,
    Object? lastRecoveryProbeAt = _unset,
    bool? vpsConfigured,
    bool? localAvailable,
    bool? halfOpenProbing,
  }) => BackendRouteSnapshot(
    mode: mode ?? this.mode,
    activeRoute: activeRoute ?? this.activeRoute,
    consecutiveLocalFailures:
        consecutiveLocalFailures ?? this.consecutiveLocalFailures,
    failureThreshold: failureThreshold ?? this.failureThreshold,
    lastFailureReason: identical(lastFailureReason, _unset)
        ? this.lastFailureReason
        : lastFailureReason as String?,
    lastSwitchAt: identical(lastSwitchAt, _unset)
        ? this.lastSwitchAt
        : lastSwitchAt as DateTime?,
    lastRecoveryProbeAt: identical(lastRecoveryProbeAt, _unset)
        ? this.lastRecoveryProbeAt
        : lastRecoveryProbeAt as DateTime?,
    vpsConfigured: vpsConfigured ?? this.vpsConfigured,
    localAvailable: localAvailable ?? this.localAvailable,
    halfOpenProbing: halfOpenProbing ?? this.halfOpenProbing,
  );
}

/// Dual-path [BackendTransport] that prefers the local Rust core and
/// automatically fails over to a signed remote VPS backend after consecutive
/// local failures, with half-open recovery probes after a cooldown interval.
class FailoverBackendTransport implements BackendTransport {
  FailoverBackendTransport({
    required this.localTransport,
    required this.vpsTransport,
    VpsFallbackPreferences? preferences,
    DateTime Function()? clock,
  }) : _preferences = preferences ?? VpsFallbackPreferences.instance,
       _clock = clock ?? DateTime.now {
    final initialConfig = _preferences.config.value;
    state = ValueNotifier<BackendRouteSnapshot>(
      BackendRouteSnapshot(
        mode: initialConfig.mode,
        activeRoute: initialConfig.mode == BackendRouteMode.vpsOnly
            ? ActiveBackendRoute.vps
            : ActiveBackendRoute.local,
        consecutiveLocalFailures: 0,
        failureThreshold: initialConfig.failureThreshold,
        vpsConfigured: _preferences.isVpsReady,
        localAvailable: true,
        halfOpenProbing: false,
      ),
    );
    _preferences.config.addListener(_onPreferencesChanged);
    _preferences.customSecret.addListener(_onPreferencesChanged);
  }

  final BackendTransport localTransport;
  final VpsBackendTransport vpsTransport;
  final VpsFallbackPreferences _preferences;
  final DateTime Function() _clock;

  late final ValueNotifier<BackendRouteSnapshot> state;

  int _routeEpoch = 0;
  int _stateEpoch = 0;
  bool _probeInFlight = false;
  int _probeSequence = 0;
  bool _closed = false;

  RustBackendTransport? get localRustTransport =>
      localTransport is RustBackendTransport
      ? localTransport as RustBackendTransport
      : null;

  @override
  String get baseUrl => localTransport.baseUrl;

  @override
  String get capability => localTransport.capability;

  @override
  int get routeEpoch => _routeEpoch;

  static final RegExp _commentWritePattern = RegExp(
    r'^/api/v1/comments/[^/]+/(digg|reply)$',
  );
  static final RegExp _seriesCommentAddPattern = RegExp(
    r'^/api/v1/series/[^/]+/comments/add$',
  );
  static final RegExp _danmakuAddPattern = RegExp(
    r'^/api/v1/videos/[^/]+/danmaku/add$',
  );

  static String _normalizePath(Uri url) {
    final raw = url.path;
    if (raw.isEmpty || raw == '/') return '/';
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  static bool _isHealthPath(String path) => path == '/health';

  static bool _isStrictLocalOnlyPath(String path) =>
      path == '/api/v1/account/fanqie/history' ||
      path == '/api/v1/account/fanqie/library';

  static bool _isDeviceBoundWritePath(String path) =>
      path == '/api/v1/comments/config/set' ||
      _commentWritePattern.hasMatch(path) ||
      _seriesCommentAddPattern.hasMatch(path) ||
      _danmakuAddPattern.hasMatch(path);

  bool _canUseVpsFor(Uri url) {
    final path = _normalizePath(url);
    if (_isHealthPath(path) || _isStrictLocalOnlyPath(path)) return false;
    if (_isDeviceBoundWritePath(path) &&
        _preferences.config.value.mode == BackendRouteMode.auto) {
      return false;
    }
    return true;
  }

  void _onPreferencesChanged() {
    if (_closed) return;
    final config = _preferences.config.value;
    _stateEpoch++;
    _routeEpoch++;
    _probeInFlight = false;
    final current = state.value;
    final ready = _preferences.isVpsReady;
    // Editing the remote endpoint invalidates pending requests, but does not
    // establish that the local core recovered. Keep the original probe timer.
    if (config.mode == BackendRouteMode.auto &&
        current.mode == BackendRouteMode.auto &&
        current.activeRoute == ActiveBackendRoute.vps &&
        ready) {
      state.value = current.copyWith(
        failureThreshold: config.failureThreshold,
        vpsConfigured: ready,
        halfOpenProbing: false,
      );
      return;
    }
    final nextRoute = switch (config.mode) {
      BackendRouteMode.localOnly => ActiveBackendRoute.local,
      BackendRouteMode.vpsOnly => ActiveBackendRoute.vps,
      BackendRouteMode.auto => ActiveBackendRoute.local,
    };
    state.value = state.value.copyWith(
      mode: config.mode,
      activeRoute: nextRoute,
      consecutiveLocalFailures: 0,
      failureThreshold: config.failureThreshold,
      lastFailureReason: null,
      lastSwitchAt: null,
      lastRecoveryProbeAt: null,
      vpsConfigured: ready,
      halfOpenProbing: false,
    );
  }

  /// Manually resets failover circuit state and returns to the local route
  /// when in [BackendRouteMode.auto].
  void resetFailoverState() {
    if (_closed) return;
    final config = _preferences.config.value;
    _stateEpoch++;
    _routeEpoch++;
    _probeInFlight = false;
    state.value = state.value.copyWith(
      mode: config.mode,
      activeRoute: config.mode == BackendRouteMode.vpsOnly
          ? ActiveBackendRoute.vps
          : ActiveBackendRoute.local,
      consecutiveLocalFailures: 0,
      failureThreshold: config.failureThreshold,
      lastFailureReason: null,
      lastSwitchAt: null,
      lastRecoveryProbeAt: null,
      vpsConfigured: _preferences.isVpsReady,
      localAvailable: true,
      halfOpenProbing: false,
    );
  }

  /// Immediately trips to VPS in [BackendRouteMode.auto] when the local core
  /// failed to start and a VPS backend is configured.
  void markLocalUnavailable(String reason) {
    if (_closed) return;
    final config = _preferences.config.value;
    if (config.mode != BackendRouteMode.auto || !_preferences.isVpsReady) {
      return;
    }
    _stateEpoch++;
    _routeEpoch++;
    _probeInFlight = false;
    state.value = state.value.copyWith(
      mode: config.mode,
      activeRoute: ActiveBackendRoute.vps,
      consecutiveLocalFailures: config.failureThreshold,
      failureThreshold: config.failureThreshold,
      lastFailureReason: reason,
      lastSwitchAt: _clock(),
      lastRecoveryProbeAt: null,
      vpsConfigured: true,
      localAvailable: false,
      halfOpenProbing: false,
    );
    AppLog.w('backend', '本地核心不可用（$reason），已切换到远程线路');
  }

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    if (request != null && request.isCancelled) {
      throw BackendRequestAborted('请求已取消');
    }

    final path = _normalizePath(url);
    // `/health` and Fanqie account cookie routes NEVER leave the device.
    if (_isHealthPath(path) || _isStrictLocalOnlyPath(path)) {
      return localTransport.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }

    final config = _preferences.config.value;
    final vpsReady = _preferences.isVpsReady;
    if (config.mode == BackendRouteMode.localOnly) {
      return localTransport.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }
    if (config.mode == BackendRouteMode.vpsOnly) {
      return vpsTransport.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }

    // Auto mode: keep device-bound write routes strictly local.
    if (_isDeviceBoundWritePath(path)) {
      return localTransport.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }

    final watch = Stopwatch()..start();
    final totalBudget = timeout ?? const Duration(seconds: 20);
    final epoch = _stateEpoch;

    if (state.value.activeRoute == ActiveBackendRoute.vps && vpsReady) {
      return _sendWhileOnVps(
        method: method,
        url: url,
        body: body,
        timeout: timeout,
        totalBudget: totalBudget,
        watch: watch,
        request: request,
        config: config,
        epoch: epoch,
      );
    }

    return _sendWhileOnLocal(
      method: method,
      url: url,
      body: body,
      timeout: timeout,
      totalBudget: totalBudget,
      watch: watch,
      request: request,
      config: config,
      vpsReady: vpsReady,
      epoch: epoch,
    );
  }

  Future<BackendResponse> _sendWhileOnLocal({
    required String method,
    required Uri url,
    required Uint8List? body,
    required Duration? timeout,
    required Duration totalBudget,
    required Stopwatch watch,
    required BackendRequest? request,
    required VpsFallbackConfig config,
    required bool vpsReady,
    required int epoch,
  }) async {
    final nextFailure = state.value.consecutiveLocalFailures + 1;
    final willReachThreshold =
        vpsReady &&
        nextFailure >= config.failureThreshold &&
        _canUseVpsFor(url) &&
        request?.isCancelled != true;
    // Only reserve time for a VPS retry when this failure can actually trip
    // the circuit; healthy/non-tripping requests keep the caller's timeout.
    final localTimeout = willReachThreshold
        ? _splitLocalTimeout(totalBudget - watch.elapsed)
        : timeout;

    BackendResponse? localResponse;
    Object? localError;
    StackTrace? localStack;
    String? failureReason;

    try {
      final response = await localTransport.send(
        method,
        url,
        body: body,
        timeout: localTimeout,
        request: request,
      );
      failureReason = _localFailureReasonForResponse(response);
      if (failureReason == null) {
        if (_stateEpoch == epoch && !_closed) {
          if (state.value.consecutiveLocalFailures != 0 ||
              !state.value.localAvailable) {
            state.value = state.value.copyWith(
              consecutiveLocalFailures: 0,
              localAvailable: true,
              vpsConfigured: vpsReady,
            );
          }
        }
        return response;
      }
      localResponse = response;
    } catch (error, stack) {
      // A route transition (e.g. startup failover or a manual switch to VPS)
      // may have happened while this request was parked on local startup.
      // Retry transparently on VPS instead of surfacing a stale local error.
      if (_stateEpoch != epoch &&
          !_closed &&
          state.value.activeRoute == ActiveBackendRoute.vps &&
          _preferences.isVpsReady &&
          _canUseVpsFor(url) &&
          request?.isCancelled != true) {
        return vpsTransport.send(
          method,
          url,
          body: body,
          timeout: _remainingVpsTimeout(timeout, totalBudget, watch),
          request: request,
        );
      }
      if (!_isLocalFailureError(error, request)) {
        Error.throwWithStackTrace(error, stack);
      }
      localError = error;
      localStack = stack;
      failureReason = _describeError(error);
    }

    if (!vpsReady || _stateEpoch != epoch || _closed) {
      if (localResponse != null) return localResponse;
      Error.throwWithStackTrace(localError!, localStack!);
    }

    final threshold = config.failureThreshold;
    final nextFailures = state.value.consecutiveLocalFailures + 1;
    if (nextFailures < threshold) {
      if (_stateEpoch == epoch && !_closed) {
        state.value = state.value.copyWith(
          consecutiveLocalFailures: nextFailures,
          lastFailureReason: failureReason,
          vpsConfigured: true,
        );
      }
      if (localResponse != null) return localResponse;
      Error.throwWithStackTrace(localError!, localStack!);
    }

    // Threshold reached: immediately retry this request via VPS with remaining
    // budget. Only trip the circuit if VPS actually responds successfully
    // enough (401/403/5xx are not evidence the VPS route works).
    final vpsTimeout = _remainingVpsTimeout(timeout, totalBudget, watch);
    BackendResponse? vpsResponse;
    Object? vpsError;
    StackTrace? vpsStack;
    try {
      vpsResponse = await vpsTransport.send(
        method,
        url,
        body: body,
        timeout: vpsTimeout,
        request: request,
      );
    } catch (error, stack) {
      vpsError = error;
      vpsStack = stack;
    }

    if (vpsResponse != null) {
      final statusCode = vpsResponse.statusCode;
      final vpsHealthy =
          statusCode < 500 && statusCode != 401 && statusCode != 403;
      if (vpsHealthy) {
        if (_stateEpoch == epoch && !_closed) {
          _stateEpoch++;
          _routeEpoch++;
          _probeInFlight = false;
          state.value = state.value.copyWith(
            activeRoute: ActiveBackendRoute.vps,
            consecutiveLocalFailures: nextFailures,
            lastFailureReason: failureReason,
            lastSwitchAt: _clock(),
            lastRecoveryProbeAt: null,
            vpsConfigured: true,
            localAvailable: false,
            halfOpenProbing: false,
          );
          AppLog.w(
            'backend',
            '本地核心连续失败 $nextFailures 次（$failureReason），已自动切换到远程线路',
          );
        }
        return vpsResponse;
      }

      // VPS answered 401/403/5xx: keep local active and avoid sticky VPS
      // cooldown. Preserve the existing "both failed -> rethrow localError"
      // contract.
      if (_stateEpoch == epoch && !_closed) {
        final clamped = threshold > 1 ? threshold - 1 : 0;
        state.value = state.value.copyWith(
          activeRoute: ActiveBackendRoute.local,
          consecutiveLocalFailures: clamped,
          lastFailureReason: failureReason,
          vpsConfigured: true,
          halfOpenProbing: false,
        );
        AppLog.w('backend', '远程线路返回 HTTP $statusCode，保持本地线路并重置冷却');
      }
      if (localResponse != null) return localResponse;
      Error.throwWithStackTrace(localError!, localStack!);
    }

    if (request != null && request.isCancelled) {
      throw BackendRequestAborted('请求已取消');
    }
    if (_stateEpoch == epoch && !_closed) {
      // Offline / both-failed guard: do not enter sticky VPS cooldown.
      final clamped = threshold > 1 ? threshold - 1 : 0;
      state.value = state.value.copyWith(
        activeRoute: ActiveBackendRoute.local,
        consecutiveLocalFailures: clamped,
        lastFailureReason: failureReason,
        vpsConfigured: true,
        halfOpenProbing: false,
      );
    }
    if (localResponse != null) return localResponse;
    Error.throwWithStackTrace(localError ?? vpsError!, localStack ?? vpsStack!);
  }

  Future<BackendResponse> _sendWhileOnVps({
    required String method,
    required Uri url,
    required Uint8List? body,
    required Duration? timeout,
    required Duration totalBudget,
    required Stopwatch watch,
    required BackendRequest? request,
    required VpsFallbackConfig config,
    required int epoch,
  }) async {
    final now = _clock();
    final anchor = state.value.lastRecoveryProbeAt ?? state.value.lastSwitchAt;
    final cooldownElapsed =
        anchor == null || now.difference(anchor) >= config.recoveryInterval;
    final canProbe =
        cooldownElapsed &&
        !_probeInFlight &&
        method.trim().toUpperCase() == 'GET' &&
        body == null;

    if (!canProbe) {
      return vpsTransport.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }

    // Synchronous single-flight guard prevents concurrent GETs from stampeding
    // local recovery probes at the cooldown boundary.
    _probeInFlight = true;
    final probeSeq = ++_probeSequence;
    if (_stateEpoch == epoch && !_closed) {
      state.value = state.value.copyWith(halfOpenProbing: true);
    }

    void releaseProbe() {
      if (_stateEpoch == epoch && _probeSequence == probeSeq) {
        _probeInFlight = false;
      }
    }

    try {
      final healthHealthy = await _probeLocalHealth(
        totalBudget - watch.elapsed,
        request,
      );
      // The /health probe is finished; release the single-flight slot before
      // any fallback VPS request so a stale probe cannot block later requests.
      releaseProbe();
      if (request != null && request.isCancelled) {
        throw BackendRequestAborted('请求已取消');
      }
      if (!healthHealthy) {
        if (_stateEpoch == epoch && !_closed) {
          state.value = state.value.copyWith(
            lastRecoveryProbeAt: _clock(),
            localAvailable: false,
            halfOpenProbing: false,
          );
        }
        return await vpsTransport.send(
          method,
          url,
          body: body,
          timeout: _remainingVpsTimeout(timeout, totalBudget, watch),
          request: request,
        );
      }

      // Local `/health` answered 200: trial THIS GET request on local.
      final trialTimeout = _halfOpenTrialTimeout(totalBudget - watch.elapsed);
      try {
        final localResponse = await localTransport.send(
          method,
          url,
          body: body,
          timeout: trialTimeout,
          request: request,
        );
        final failureReason = _localFailureReasonForResponse(localResponse);
        if (failureReason == null) {
          if (_stateEpoch == epoch && !_closed) {
            _stateEpoch++;
            _routeEpoch++;
            state.value = state.value.copyWith(
              activeRoute: ActiveBackendRoute.local,
              consecutiveLocalFailures: 0,
              lastFailureReason: null,
              lastRecoveryProbeAt: _clock(),
              localAvailable: true,
              halfOpenProbing: false,
            );
            AppLog.i('backend', '本地核心恢复正常，已自动切回本地线路');
          }
          return localResponse;
        }
      } catch (error) {
        if (request != null && request.isCancelled) {
          throw BackendRequestAborted('请求已取消');
        }
        if (!_isLocalFailureError(error, request)) {
          rethrow;
        }
      }

      // Trial failed: stay on VPS and transparently serve this request via VPS.
      if (_stateEpoch == epoch && !_closed) {
        state.value = state.value.copyWith(
          lastRecoveryProbeAt: _clock(),
          localAvailable: false,
          halfOpenProbing: false,
        );
      }
      return await vpsTransport.send(
        method,
        url,
        body: body,
        timeout: _remainingVpsTimeout(timeout, totalBudget, watch),
        request: request,
      );
    } finally {
      final ownsProbe = _probeSequence == probeSeq;
      releaseProbe();
      if (ownsProbe &&
          _stateEpoch == epoch &&
          !_closed &&
          state.value.halfOpenProbing) {
        state.value = state.value.copyWith(halfOpenProbing: false);
      }
    }
  }

  Future<bool> _probeLocalHealth(
    Duration remaining,
    BackendRequest? request,
  ) async {
    final cap = const Duration(milliseconds: 1500);
    final probeTimeout = remaining > Duration.zero && remaining < cap
        ? remaining
        : cap;
    final base = localTransport.baseUrl.isNotEmpty
        ? localTransport.baseUrl
        : 'http://127.0.0.1:${RustBackendTransport.defaultPort}';
    final normalizedBase = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    try {
      final response = await localTransport.send(
        'GET',
        Uri.parse('$normalizedBase/health'),
        timeout: probeTimeout,
        request: request,
      );
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  static Duration _splitLocalTimeout(Duration remaining) {
    if (remaining <= Duration.zero) return const Duration(milliseconds: 50);
    final cap = remaining > const Duration(seconds: 30)
        ? const Duration(seconds: 45)
        : const Duration(seconds: 10);
    final share = Duration(
      milliseconds: (remaining.inMilliseconds * 0.55).round(),
    );
    final clamped = share < cap ? share : cap;
    return clamped > Duration.zero ? clamped : const Duration(milliseconds: 50);
  }

  static Duration _halfOpenTrialTimeout(Duration remaining) {
    if (remaining <= Duration.zero) return const Duration(milliseconds: 50);
    const cap = Duration(seconds: 5);
    final share = Duration(
      milliseconds: (remaining.inMilliseconds * 0.35).round(),
    );
    final clamped = share < cap ? share : cap;
    return clamped > Duration.zero ? clamped : const Duration(milliseconds: 50);
  }

  static Duration? _remainingVpsTimeout(
    Duration? callerTimeout,
    Duration totalBudget,
    Stopwatch watch,
  ) {
    if (callerTimeout == null) return null;
    final remaining = totalBudget - watch.elapsed;
    if (remaining > Duration.zero) return remaining;
    return const Duration(milliseconds: 200);
  }

  static bool _isLocalFailureError(Object error, BackendRequest? request) {
    if (request != null && request.isCancelled) return false;
    return error is SocketException ||
        error is TimeoutException ||
        error is http.ClientException ||
        error is StateError ||
        error is BackendRequestAborted;
  }

  static String? _localFailureReasonForResponse(BackendResponse response) {
    if (response.statusCode >= 500) {
      return 'HTTP ${response.statusCode}';
    }
    if (response.statusCode == 200 && response.body.isNotEmpty) {
      final text = utf8.decode(response.body, allowMalformed: true);
      if (text.contains('get device:') || text.contains('device_register:')) {
        try {
          final decoded = jsonDecode(text);
          if (decoded is Map && decoded['success'] == false) {
            return '本地设备初始化失败';
          }
        } catch (_) {}
      }
    }
    return null;
  }

  static String _describeError(Object error) {
    if (error is BackendRequestAborted) return error.message;
    return '${error.runtimeType}';
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _preferences.config.removeListener(_onPreferencesChanged);
    _preferences.customSecret.removeListener(_onPreferencesChanged);
    state.dispose();
    await Future.wait<void>([localTransport.close(), vpsTransport.close()]);
  }
}
