import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_locale_service.dart';
import 'app_theme.dart';
import 'app_theme_style.dart';
import 'renderer_capabilities.dart';

/// 首帧之前的外观预热：只读主题 / 墨水屏 / OLED 三个键，写进全局 notifier。
///
/// 首帧主题：本地数据还没读完就画骨架，会让「系统浅色 + 应用内强制深色 /
/// 墨水屏」的用户先闪一整屏浅色。外观偏好只有几个键，读它比整包本地数据
/// 快得多，所以先单独预热一次，再进 runApp。
///
/// 失败不阻塞启动：整包本地数据后面还会再读一次并覆盖。样式键的 `load()`
/// 自带去重与错误吞掉，这里提前调用只是把样式键也带进首帧。
///
/// 渲染能力探测只在后台发起、不参与等待：它的超时上限是
/// [rendererProbeTimeout]（2s），若与偏好一起 await 会吃光 [primeWithBudget]
/// 的预算。探测本身幂等去重，结果通过 [softwareGpuRenderingNotifier] 通知
/// 界面重建，晚到不影响首帧主题的正确性。
///
/// [styleStore] 只给测试用：`AppThemeStyleStore.instance` 是单例，第一次
/// `load()` 之后就不再读盘，测试没法用它验证样式键这一段。
Future<void> primeAppearance({
  AppThemeStyleStore? styleStore,
  @visibleForTesting Future<void> Function()? probeRenderer,
}) async {
  Future<void> runRendererProbe() async {
    try {
      await (probeRenderer ?? probeRendererCapabilities)();
    } catch (_) {
      // 渲染能力探测失败只回落默认硬件路径，不阻塞外观预热。
    }
  }

  Future<void> loadPreferences() async {
    try {
      await (styleStore ?? AppThemeStyleStore.instance).load();
      final sp = await SharedPreferences.getInstance();
      // 与整包本地数据同形：`getString` 在键值被历史写成非 String 时会抛
      // TypeError，一旦抛出会把同一 try 里的墨水屏/OLED 一起吞掉——那正是用户
      // 首帧要闪浅色的场景。这里按值判类型，脏数据退化成默认主题。
      final savedTheme = sp.get(themeModeKey);
      themeModeNotifier.value = themeModeFromName(
        savedTheme is String ? savedTheme : null,
      );
      einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
      oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
      themeTransitionEnabledNotifier.value =
          sp.get(themeTransitionEnabledKey) is bool
          ? sp.getBool(themeTransitionEnabledKey)!
          : true;
      AppLocaleService.instance.loadFrom(sp);
    } catch (_) {
      // 读不到就沿用初值，行为与预热前一致。
    }
  }

  // 探测立即发起但不等它：预算只用来等偏好读取，不被平台通道的超时吃掉。
  unawaited(runRendererProbe());
  await loadPreferences();
}

/// 带等待上限的预热：`runApp` 不能为了等偏好而被平台通道无限期挡住。
///
/// 超时就按默认值启动；预热本身继续在后台跑完（幂等，读到的值与整包本地
/// 数据一致，晚到也不会打架）。渲染能力探测同样在后台进行，不占这份预算。
/// 抽成独立函数是为了能单测这条超时路径。
Future<void> primeWithBudget(
  Duration budget, {
  AppThemeStyleStore? styleStore,
  @visibleForTesting Future<void> Function()? probeRenderer,
}) async {
  await primeAppearance(
    styleStore: styleStore,
    probeRenderer: probeRenderer,
  ).timeout(budget, onTimeout: () {});
}
