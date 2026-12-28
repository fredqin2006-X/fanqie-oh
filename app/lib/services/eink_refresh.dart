import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';
import 'platform_channel.dart';
import 'reader_preferences.dart';

/// 原生层探测到的厂商 EPD 能力。
@immutable
class EinkCapabilities {
  const EinkCapabilities({
    required this.driver,
    required this.canFullRefresh,
    required this.canFastMode,
    this.diagnostics = '',
  });

  static const unsupported = EinkCapabilities(
    driver: 'none',
    canFullRefresh: false,
    canFastMode: false,
  );

  final String driver;
  final bool canFullRefresh;
  final bool canFastMode;
  final String diagnostics;

  bool get hasAnyCapability => canFullRefresh || canFastMode;

  /// 按设备实际能力返回可展示的刷新模式列表；普通设备为空（UI 整行隐藏）。
  List<EinkRefreshMode> get supportedModes {
    if (!hasAnyCapability) return const [];
    return [
      EinkRefreshMode.system,
      if (canFullRefresh) EinkRefreshMode.full,
      if (canFastMode) EinkRefreshMode.fast,
    ];
  }

  /// 不支持用户保存的模式时，静默降级为跟随系统。
  EinkRefreshMode resolveEffectiveMode(EinkRefreshMode requested) =>
      switch (requested) {
        EinkRefreshMode.full when canFullRefresh => EinkRefreshMode.full,
        EinkRefreshMode.fast when canFastMode => EinkRefreshMode.fast,
        _ => EinkRefreshMode.system,
      };

  factory EinkCapabilities.fromChannel(Object? raw) {
    if (raw is! Map) return unsupported;
    final driver = raw['driver'] is String ? raw['driver'] as String : 'none';
    final canFull = raw['canFullRefresh'] == true;
    final canFast = raw['canFastMode'] == true;
    final diag = raw['diagnostics'] is String
        ? raw['diagnostics'] as String
        : '';
    return EinkCapabilities(
      driver: driver,
      canFullRefresh: canFull,
      canFastMode: canFast,
      diagnostics: diag,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EinkCapabilities &&
          other.driver == driver &&
          other.canFullRefresh == canFullRefresh &&
          other.canFastMode == canFastMode &&
          other.diagnostics == diagnostics;

  @override
  int get hashCode =>
      Object.hash(driver, canFullRefresh, canFastMode, diagnostics);
}

/// 墨水屏整屏刷新与厂商 EPD 刷新模式调度。
///
/// 首选厂商接口：通过原生通道 `fqapp/eink-refresh` 按驱动链反射调用海信
/// (`EpdManager.forceClear`)、文石 BOOX (`View` 底层 EPD 扩展)、国产 `eink`
/// 服务 (`sendOneFullFrame`) 等厂商接口，零厂商 SDK 依赖。
///
/// 无硬件接口时：[capabilities] 返回 [EinkCapabilities.unsupported]，UI 隐藏
/// 刷新模式选项，[requestRefresh] 退回软件白闪 [flashRequest]；任何平台异常
/// 均静默吞掉，普通手机零影响。
class EinkRefreshService {
  static final EinkRefreshService instance = EinkRefreshService();

  static const _channel = AppMethodChannel('fqapp/eink-refresh');

  EinkCapabilities? _capabilities;
  Future<EinkCapabilities>? _probing;
  int _modeRevision = 0;

  /// 已缓存的能力快照；尚未探测时返回 null。
  EinkCapabilities? get cachedCapabilities => _capabilities;

  /// 探测设备 EPD 能力，首次查询后缓存，并写入一条诊断日志供真机回测。
  Future<EinkCapabilities> get capabilities {
    final cached = _capabilities;
    if (cached != null) return Future.value(cached);
    return _probing ??= _probeCapabilities();
  }

  Future<EinkCapabilities> _probeCapabilities() async {
    EinkCapabilities resolved = EinkCapabilities.unsupported;
    try {
      final raw = await _channel.invokeMethod<Object?>('getCapabilities');
      resolved = EinkCapabilities.fromChannel(raw);
    } on MissingPluginException {
      resolved = EinkCapabilities.unsupported;
    } on PlatformException {
      resolved = EinkCapabilities.unsupported;
    }
    _capabilities = resolved;
    _probing = null;
    if (resolved.diagnostics.isNotEmpty) {
      AppLog.i('eink', 'EPD probe: ${resolved.diagnostics}');
    }
    return resolved;
  }

  /// 设备是否提供厂商硬件全刷接口。
  Future<bool> get supported async => (await capabilities).canFullRefresh;

  /// 若设备支持硬件全刷则调用一次，返回是否真正执行。调用异常按未执行处理。
  Future<bool> refreshIfSupported() async {
    if (!await supported) return false;
    try {
      return await _channel.invokeMethod<bool>('fullRefresh') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 按当前设备能力切换厂商刷新模式；不支持的模式静默降级为跟随系统。
  Future<bool> setMode(EinkRefreshMode mode) async {
    final revision = ++_modeRevision;
    final caps = await capabilities;
    if (revision != _modeRevision) return false;
    final effective = caps.resolveEffectiveMode(mode);
    if (!caps.hasAnyCapability) return mode == EinkRefreshMode.system;
    try {
      return await _channel.invokeMethod<bool>('setMode', effective.name) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 离开阅读页、切后台或退出墨水屏模式时恢复系统默认 EPD 模式。
  Future<void> restore() async {
    ++_modeRevision;
    if (_capabilities?.hasAnyCapability != true) return;
    try {
      await _channel.invokeMethod<bool>('restore');
    } on MissingPluginException {
      // 普通设备或非 Android 平台无此通道，静默忽略。
    } on PlatformException {
      // 恢复失败不阻断退出流程。
    }
  }

  /// 软件白闪请求计数：每次 +1，阅读页监听到变化就盖一次全屏白帧。
  /// 只在厂商接口不可用时由 [requestRefresh] 触发。
  final ValueNotifier<int> flashRequest = ValueNotifier(0);

  /// 请求一次整屏刷新。有厂商硬件全刷时走原生接口；否则走软件白闪回退。
  Future<void> requestRefresh() async {
    if (await supported) {
      await refreshIfSupported();
      return;
    }
    flashRequest.value++;
  }

  @visibleForTesting
  void resetForTest() => setCapabilitiesForTest(null);

  @visibleForTesting
  void setCapabilitiesForTest(EinkCapabilities? value) {
    _capabilities = value;
    _probing = null;
    ++_modeRevision;
  }
}
