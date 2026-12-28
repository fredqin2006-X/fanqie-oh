import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 详情页「整本下载」确认弹窗中「包含插图」勾选项的持久化偏好。
///
/// 跨书、跨会话记住用户上次确认下载时的选择，默认不勾选（仅缓存正文）。
class DetailDownloadPreferences {
  DetailDownloadPreferences._();

  static final DetailDownloadPreferences instance =
      DetailDownloadPreferences._();

  static const key = 'detail_download_include_illustrations';

  bool _loaded = false;
  Future<bool>? _loading;
  Future<void> _writes = Future<void>.value();
  int _revision = 0;
  int _resetEpoch = 0;
  bool _includeIllustrations = false;

  /// 上次确认整本下载时是否勾选「包含插图」。读取前默认为 false。
  bool get includeIllustrations => _includeIllustrations;

  /// 从 SharedPreferences 载入；损坏或缺失时保持默认 false。
  Future<bool> load() {
    if (_loaded) return Future<bool>.value(_includeIllustrations);
    final inFlight = _loading;
    if (inFlight != null) return inFlight;
    late final Future<bool> pending;
    pending = _loadFromDisk().whenComplete(() {
      if (identical(_loading, pending)) {
        _loading = null;
      }
    });
    _loading = pending;
    return pending;
  }

  Future<bool> _loadFromDisk() async {
    final startRevision = _revision;
    try {
      final sp = await SharedPreferences.getInstance();
      if (_revision == startRevision) {
        final raw = sp.get(key);
        _includeIllustrations = raw is bool ? raw : false;
        _loaded = true;
      }
    } catch (_) {
      // 读不到可选偏好时保持默认（不含插图），允许后续再次尝试读取。
    }
    return _includeIllustrations;
  }

  /// 写入并返回是否落盘成功；失败时会话内的值仍然生效。
  Future<bool> save(bool value) {
    _includeIllustrations = value;
    _loaded = true;
    ++_revision;
    final epoch = _resetEpoch;
    final saved = _writes.then((_) async {
      if (_resetEpoch != epoch) return false;
      try {
        final sp = await SharedPreferences.getInstance();
        if (_resetEpoch != epoch) return false;
        return await sp.setBool(key, value);
      } catch (_) {
        return false;
      }
    });
    _writes = saved.then<void>((_) {});
    return saved;
  }

  /// 忘掉已加载状态，让下一次 [load] 重新读 SharedPreferences。
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    _writes = Future<void>.value();
    ++_revision;
    ++_resetEpoch;
    _includeIllustrations = false;
  }
}
