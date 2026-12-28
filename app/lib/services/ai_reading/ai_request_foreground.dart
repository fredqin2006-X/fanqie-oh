import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ai_client.dart';

/// Holds an Android `dataSync` foreground service while AI HTTP calls run.
///
/// The service is what keeps the process and network alive after the screen
/// turns off. It is deliberately fail-closed: when it cannot start, the caller
/// must not send a request that Android would freeze halfway through.
class AiRequestForeground {
  const AiRequestForeground._();

  static const _channel = MethodChannel('fqapp/ai_request');
  static bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;
  static bool _handlerInstalled = false;
  static final _aborts = <Completer<void>>{};

  static final _active = <AiRequestLease>[];
  static void Function(String? bookId, bool batch)? onOpen;
  static ({String id, String? bookId, bool batch})? _lastTarget;

  static Future<bool> supportsLiveUpdates() =>
      _capability('supportsLiveUpdates');
  static Future<bool> canPromote() => _capability('canPromote');
  static Future<bool> openPromotionSettings() =>
      _capability('openPromotionSettings');

  static Future<bool> _capability(String method) async {
    if (!_isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 每当前台通知的「停止」中止所有在途请求时递增；批处理任务监听它以便
  /// 在请求挂在连接阶段时也能立刻结束整批，而不是等到底层超时。
  static final ValueNotifier<int> stopEpoch = ValueNotifier<int>(0);

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'serviceStopped') {
        _abortAll();
      } else if (call.method == 'openTask') {
        final target = _lastTarget;
        if (target != null && call.arguments == target.id) {
          onOpen?.call(target.bookId, target.batch);
        }
      }
      return null;
    });
  }

  @visibleForTesting
  static void debugServiceStopped() => _abortAll();

  static void _abortAll() {
    final aborts = _aborts.toList(growable: false);
    _aborts.clear();
    _active.clear();
    _lastTarget = null;
    for (final abort in aborts) {
      if (!abort.isCompleted) abort.complete();
    }
    stopEpoch.value += 1;
  }

  /// Asks Android 13+ for the notification permission once. The foreground
  /// service still works when this is denied; only the visible stop action
  /// disappears, so callers must not block a request on the result.
  static Future<bool> ensureNotificationPermission() async {
    if (!_isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestNotifications') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      debugPrint('[AI] notification permission request failed: ${error.code}');
      return false;
    } catch (error) {
      debugPrint('[AI] notification permission request failed: $error');
      return false;
    }
  }

  // The batch owns the card across chapter boundaries. Ordinary concurrent
  // requests keep their latest state until the visible request releases it.
  static AiRequestLease? get _visible =>
      _active.where((task) => task.batch).firstOrNull ?? _active.firstOrNull;

  static Future<void> _publish(
    AiRequestLease lease, {
    bool finished = false,
  }) async {
    final id = lease._leaseId;
    if (id == null) return;
    _lastTarget = (id: id, bookId: lease.bookId, batch: lease.batch);
    try {
      await _channel.invokeMethod<void>('updateNotification', {
        'leaseId': id,
        'title': lease.title,
        'text': lease._text,
        'finished': finished,
        'live': !finished && lease.batch && lease._live,
        if (lease._total > 0) ...{
          'completed': lease._done,
          'total': lease._total,
        },
      });
    } catch (error) {
      debugPrint('[AI] notification update failed: $error');
    }
  }

  /// Returns only after Android has actually entered the foreground state.
  ///
  /// Non-Android platforms are a no-op; iOS/desktop keep their existing
  /// foreground-only behaviour.
  static Future<AiRequestLease> acquire({
    String title = 'AI 校对',
    String? bookId,
    bool batch = false,
  }) async {
    if (!_isAndroid) return AiRequestLease._(null, null, title, bookId, batch);
    _installHandler();
    final abort = Completer<void>();
    _aborts.add(abort);
    final String leaseId;
    try {
      final result = await _channel.invokeMethod<String>('acquire');
      if (result == null || result.isEmpty) {
        throw AiNetworkException('FOREGROUND_UNAVAILABLE', '无法保持后台连接，已取消本次请求');
      }
      leaseId = result;
    } on AiNetworkException {
      _aborts.remove(abort);
      rethrow;
    } on PlatformException catch (error) {
      _aborts.remove(abort);
      throw AiNetworkException(error.code, error.message ?? '无法启动 AI 前台服务');
    } on MissingPluginException {
      _aborts.remove(abort);
      throw const AiNetworkException(
        'FOREGROUND_UNAVAILABLE',
        '当前安装包缺少 AI 前台服务',
      );
    } catch (error) {
      _aborts.remove(abort);
      throw AiNetworkException('FOREGROUND_UNAVAILABLE', '$error');
    }
    if (abort.isCompleted) {
      try {
        await _channel.invokeMethod<void>('release', {'leaseId': leaseId});
      } catch (error) {
        debugPrint('[AI] foreground handshake release failed: $error');
      }
      throw const AiNetworkException('FOREGROUND_STOPPED', 'AI 前台服务在启动握手期间已停止');
    }
    final lease = AiRequestLease._(leaseId, abort, title, bookId, batch);
    _active.add(lease);
    if (!batch && identical(lease, _visible)) unawaited(_publish(lease));
    return lease;
  }

  static Future<void> _release(AiRequestLease lease) async {
    final abort = lease._abort;
    if (abort != null) _aborts.remove(abort);
    final leaseId = lease._leaseId;
    if (!_isAndroid || leaseId == null) return;
    final visible = identical(lease, _visible);
    _active.remove(lease);
    if (visible) {
      final next = _visible;
      unawaited(_publish(next ?? lease, finished: next == null));
    }
    try {
      await _channel.invokeMethod<void>('release', {'leaseId': leaseId});
    } catch (error) {
      debugPrint('[AI] foreground release failed: $error');
    }
  }
}

/// One foreground-service reference. Completing [abortTrigger] makes the
/// underlying HTTP request stop instead of continuing to generate after the
/// user stopped the task or Android timed the service out.
class AiRequestLease {
  AiRequestLease._(
    this._leaseId,
    this._abort,
    this.title,
    this.bookId,
    this.batch,
  );

  final String? _leaseId;
  final Completer<void>? _abort;
  final String title;
  final String? bookId;
  final bool batch;
  String _text = '正在连接模型…';
  int _done = 0;
  int _total = 0;
  bool _live = false;
  bool _released = false;
  String _result = '任务失败';

  Future<void>? get abortTrigger => _abort?.future;

  void update(
    String text, {
    int completed = 0,
    int total = 0,
    bool live = false,
  }) {
    if (_leaseId == null || !AiRequestForeground._active.contains(this)) return;
    if (_text == text &&
        _total == total &&
        _done == completed &&
        _live == live) {
      return;
    }
    _text = text;
    _done = completed;
    _total = total;
    _live = live;
    if (identical(this, AiRequestForeground._visible)) {
      unawaited(AiRequestForeground._publish(this));
    }
  }

  void finish([String result = '任务已完成']) => _result = result;

  Future<void> release() {
    if (_released) return Future<void>.value();
    _released = true;
    _text = _result;
    return AiRequestForeground._release(this);
  }
}
