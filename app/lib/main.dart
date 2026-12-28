import 'dart:io' show Platform, stderr;

import 'services/tablet_preferences.dart';
import 'widgets/tablet_layout.dart';
import 'widgets/liquid_theme_reveal.dart';
import 'widgets/system_insets_scope.dart';
import 'services/audio_downloader.dart';
import 'widgets/desktop_app_frame.dart';
import 'widgets/desktop_shell_scope.dart';
import 'services/native_player.dart';
import 'services/desktop_platform.dart';
import 'services/desktop_listening_volume.dart';
import 'services/platform_capabilities.dart';
import 'services/platform_channel.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/foundation.dart'
    show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'dart:async';

import 'services/linux_platform.dart';
import 'services/ios_platform.dart';

import 'pages/home_page.dart';
import 'pages/api_service_page.dart';
import 'pages/audio_page.dart';
import 'pages/cached_library_page.dart';
import 'pages/drama_page.dart';
import 'pages/library_page.dart';
import 'pages/mine_page.dart';
import 'pages/plugin_source_pages.dart';
import 'pages/theme_page.dart';
import 'services/app_hive.dart';
import 'services/app_log.dart';
import 'services/chinese_render_binding.dart';
import 'services/logging/application_exit_info.dart';
import 'services/frame_stats.dart';
import 'services/shell_visibility.dart';
import 'services/app_theme.dart';
import 'services/app_theme_style.dart';
import 'services/appearance_prewarm.dart';
import 'services/renderer_capabilities.dart';
import 'widgets/wenku/src/performance_preferences.dart';
import 'services/app_style_tokens.dart';
import 'services/classic_shelf_header_preferences.dart';
import 'services/api_client.dart';
import 'services/ai_reading/ai_controller.dart';
import 'services/ai_reading/ai_request_foreground.dart';
import 'pages/ai_reading/settings/ai_task_routes.dart';
import 'services/sync/multi_device_sync_service.dart';
import 'services/audio_download_store.dart';
import 'services/audio_floating_routes.dart';
import 'services/drama_cache_preferences.dart';
import 'services/audio_preferences.dart';
import 'services/drama_feature_preferences.dart';
import 'services/drama_orientation.dart';
import 'services/player_panel_preferences.dart';
import 'services/player_preferences.dart';
import 'services/pip_service.dart';
import 'services/player_layout_preferences.dart';
import 'services/backend_service.dart';
import 'services/boss_key_preferences.dart';
import 'services/boss_key_service.dart';
import 'services/playback_hotkey_service.dart';
import 'services/network_proxy_preferences.dart';
import 'services/vps_fallback_preferences.dart';
import 'services/digg_store.dart';
import 'services/legacy_encrypted_hive_migration.dart';
import 'services/drama_channel_preferences.dart';
import 'services/drama_download_store.dart';
import 'services/drama_downloader.dart';
import 'services/fair_memory.dart';
import 'services/connectivity_status.dart';
import 'l10n/app_localizations.dart';
import 'services/app_locale_service.dart';
import 'services/home_feed_cache.dart';
import 'services/harmony_player_licenses.dart';
import 'services/haptic_preferences.dart';
import 'services/library_store.dart';
import 'services/last_read_launcher.dart';
import 'services/legado_source_store.dart';
import 'services/legacy_ui_notice.dart';
import 'services/plugin_manager.dart';
import 'services/rank_cache.dart';
import 'services/player_style_config.dart';
import 'services/short_series_font_scale.dart';
import 'services/playlet_share.dart';
import 'services/poster_cache.dart';
import 'services/shelf_group_store.dart';
import 'services/shelf_store.dart';
import 'services/shelf_view_store.dart';
import 'services/secure_key_provider.dart';
import 'services/startup_failure.dart';
import 'services/startup_preferences.dart';
import 'services/windows_hive_data_migration.dart';
import 'services/windows_portable_profile.dart';
import 'services/swipe_guide_store.dart';
import 'services/third_party_licenses.dart';
import 'widgets/lazy_indexed_stack.dart';
import 'widgets/app_ui/app_ui_scope.dart';
import 'widgets/app_lock_gate.dart';
import 'widgets/dock_auto_hide.dart';
import 'widgets/root_back_coordinator.dart';
import 'widgets/shell_dock.dart';
import 'widgets/unsupported_feature_page.dart';
import 'widgets/home/home_design.dart';
import 'platform/display_safe_area.dart';
import 'platform/harmony_floating_window.dart';
import 'widgets/home/home_skeleton.dart';
import 'widgets/home/classic_home_skeleton.dart';

Future<void> main() async {
  if (WindowsPortableProfile.enabled) WindowsPortableProfile.install();
  // 绑定初始化与 runApp 必须处在同一个 Zone：此前 `ensureInitialized` 在
  // Zone 外、`runApp` 在 `runZonedGuarded` 里，Flutter 每次冷启动都会断言
  // 「Zone mismatch」并把它当成框架异常抛出来（真机 app.log 每次启动一条
  // `[E] framework: Zone mismatch`，2026-10-25），把真正的异常淹没在启动
  // 噪声里。因此整条启动流程收进同一个受保护的 Zone。
  await runZonedGuarded(() async {
    AppWidgetsFlutterBinding.ensureInitialized();
    registerHarmonyPlayerLicenses();
    // Explicitly clear Android's previous auto-enter parameters before playback.
    unawaited(PipService.instance.update(auto: false, width: 16, height: 9));
    // HarmonyOS keeps its own background window, stored under the same key.
    if (!HarmonyFloatingWindow.supported) {
      unawaited(
        PlayerPreferences.disableAutomaticWindows().catchError(
          (Object error, StackTrace stack) => AppLog.w(
            'startup',
            '清理自动小窗旧设置失败，功能仍强制关闭',
            error: error,
            stack: stack,
          ),
        ),
      );
    }
    // 装配失败不许挡住界面：记一条错误后照常 runApp，各页面自行退化。
    try {
      await _prepareRuntime();
    } catch (error, stack) {
      AppLog.e('main', '启动装配失败，继续挂载界面', error: error, stack: stack);
    }
    // 首帧主题：本地数据还没读完就画骨架，会让「系统浅色 + 应用内强制深色 /
    // 墨水屏」的用户先闪一整屏浅色。外观偏好只有几个键，读它比整包本地数据
    // 快得多，所以先单独预热一次，再进 runApp。
    //
    // 但这条 I/O 走平台通道，不能无上限地挡住 runApp：超时就用默认值启动，
    // `_loadLocalData` 后面还会再读一次并纠正。
    await primeWithBudget(const Duration(milliseconds: 300));
    runApp(const ProviderScope(child: FqApp()));
    if (isMacOSDesktop && Platform.environment['FQAPP_MACOS_SMOKE'] == '1') {
      WidgetsBinding.instance.waitUntilFirstFrameRasterized
          .then((_) => stderr.writeln('fqapp: first frame rasterized'))
          .ignore();
    }
  }, (error, stack) => AppLog.e('zone', '未捕获异步异常', error: error, stack: stack));
}

/// `runApp` 之前的运行时装配：桌面窗口回调、应用内日志、分享与 Rust 日志的桥。
/// 这些都不决定界面能不能起来，所以失败只记日志（见 [main]）。
Future<void> _prepareRuntime() async {
  registerPortedUiLicenses();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'sync_storage',
    ], await rootBundle.loadString('assets/licenses/sync_storage.txt'));
  });
  if (isLinuxDesktop) await LinuxPlatform.install();
  if (isWindowsDesktop || isMacOSDesktop) {
    await DesktopPlatform.instance.initialize();
  }
  // iOS 没有原生播放器通道也没有窗口管理器:把 fqapp/native_player 接到
  // 进程内的 media_kit,文件通路接到 Dart 侧实现(见 ios_platform.dart)。
  if (isIOSPlatform) await IosPlatform.install();
  // 应用内日志：接管 debugPrint 与 FlutterError.onError，未处理异步异常由
  // [main] 的 runZonedGuarded 捕获；文件持久化异步开启，失败只退回内存模式。
  AppLog.instance.install();
  unawaited(AppLog.instance.startPersistence());
  unawaited(
    ApplicationExitDiagnostics().collect().then(
      AppLog.instance.restoreExitHistory,
    ),
  );
  // 帧耗时采样（debug/profile）：真机上唯一能拿到 UI/raster 拆分的手段。
  // release 里 install() 直接返回，不产生任何开销。
  FrameStats.install();
  // 短剧分享的「系统分享」走 Android 的 Intent.ACTION_SEND
  //（官方同一条路径）。桥不可用时 PlayletShare 自动降级为复制链接，
  // 不会把失败说成成功。
  // 插件回 false 表示没能调起选择器（没有可分享的应用），必须原样返回：
  // 「调不起来」与「已分享」是两件事。
  SharePlusLite.handler = ({required title, required text}) async {
    final launched = await const AppMethodChannel(
      'fqapp/share',
    ).invokeMethod<bool>('shareText', {'title': title, 'text': text});
    return launched ?? false;
  };
  // Rust 核心日志的读取入口：日志页「Rust」视图读 runtime_dir/rust.log。
  // 核心只在 Android 落盘（桌面/测试构建不装 logger），读不到时页面给空态。
  RustLogSource.reader = BackendService.instance.readRustLog;
  if (isMediaDesktop) {
    DesktopPlatform.instance.beforeClose = LinuxPlatform.beforeClose =
        () async {
          try {
            try {
              await BossKeyService.instance.shutdown();
            } catch (error, stack) {
              AppLog.w('exit', '退出前注销老板键失败', error: error, stack: stack);
            }
            try {
              await PlaybackHotkeyService.instance.shutdown();
            } catch (error, stack) {
              AppLog.w('exit', '退出前注销全局播放快捷键失败', error: error, stack: stack);
            }
            DramaDownloader.instance.pauseAll();
            AudioDownloader.instance.pauseAll();
            await FairMemoryService.instance.flushForExit();
            try {
              if (isMediaDesktop) await NativePlayer.pauseOthers();
            } catch (error, stack) {
              // 退出路径继续往下走，但失败要留痕：否则「关闭后还有声音」无从查起。
              AppLog.w('exit', '退出前暂停播放器失败', error: error, stack: stack);
            }
            try {
              await BackendService.instance.stop();
            } catch (error, stack) {
              AppLog.w('exit', '退出前停止后端失败', error: error, stack: stack);
            }
            await MultiDeviceSyncService.instance.shutdown();
          } finally {
            await Hive.close();
          }
        };
  }
}

Future<void> _initializeLocalData() {
  final initialization = _loadLocalData();
  if (isLinuxDesktop) LinuxPlatform.localDataInitialization = initialization;
  return initialization;
}

Future<void> _loadLocalData() async {
  await StartupFailure.run(StartupStage.hive, _initializeHive);
  // HarmonyOS keeps its boxes encrypted, so there is nothing to migrate.
  if (!WindowsPortableProfile.enabled && !AppHive.encrypted) {
    await StartupFailure.run(
      StartupStage.hive,
      LegacyEncryptedHiveMigration.run,
    );
  }
  // 以下初始化互相独立（各开各的 box / 各读各的配置），串行等只会把
  // 磁盘 I/O 叠加到冷启动里；并行发起，失败语义与串行时一致：必需项
  // （书架/历史）失败仍使启动失败，可选项各自吞错退化。
  Future<void> optional(Future<void> Function() run) async {
    try {
      await run();
    } catch (error, stack) {
      // 可选项失败时启动照常继续，但必须留下可检索的记录，否则一个永远
      // 打不开的可选 box 会以「某功能默默不生效」的形式表现出来。
      AppLog.w('startup', '可选本地数据初始化失败，已跳过', error: error, stack: stack);
    }
  }

  // SharedPreferences 与主题样式原本串在并行段之后：闸门要等它们依次返回，
  // 冷启动因此多出两轮顺序 I/O。并入并行段后，闸门时长从「两段串行」变成
  // 「取最慢的一段」——等待感来自最慢的那项，不是项数之和（#318）。
  final spFuture = StartupFailure.run(
    StartupStage.sharedPreferences,
    SharedPreferences.getInstance,
  );
  final themeStyleFuture = AppThemeStyleStore.instance.load();

  // 渲染能力探测不留在闸门里：它自带 2s 超时（rendererProbeTimeout），
  // 通道挂起时会把 AppBootstrap 就绪多挡这么久。先发起、不等待，失败仍由
  // optional() 吞错留日志，结果晚到会经 softwareGpuRenderingNotifier 触发
  // FqApp 重建。
  unawaited(optional(probeRendererCapabilities));
  unawaited(
    optional(() async {
      await probeMemoryClass();
      if (!lowRamDevice.value) return;
      // The PDF reader also owns native page images outside this shared cache.
      final cache = PaintingBinding.instance.imageCache;
      const lowRamBudget = 64 * 1024 * 1024;
      if (cache.maximumSizeBytes > lowRamBudget) {
        cache.maximumSizeBytes = lowRamBudget;
      }
    }),
  );

  // 以下可选项与必需项并行发起，但不参与启动闸门等待，避免开箱与解码 I/O
  // 拖住 RootShell 挂载：
  // - HomeFeedCache / RankCache：未就绪时页面按「无缓存」降级；首页与榜单
  //   首次读取缓存前会 await 在途的 warmUp（见 pendingWarmUp），冷启动仍能
  //   拿到缓存快照，不会被骨架/网络结果抢跑。
  // - 短剧 / 听书离线记录箱：播放器与下载页只在 isReady 时才查离线命中，
  //   未就绪按「无离线」处理，完成前不会阻塞界面。
  // PluginManager / LegadoSourceStore 不在此列：启动后首帧内就有同步读取方
  // （自动打开上次阅读按书源分发、书架/首页的首帧分类），必须留在闸门内。
  // 每项仍经 optional() 包裹，失败照常吞错留日志，不会产生未处理异步错误。
  unawaited(
    Future.wait<void>([
      // 首页 feed 的冷启动缓存也是可选数据：打不开就当没有缓存，
      // 首页退化为先加载再显示，其余行为不变。
      optional(() async {
        HomeFeedCache.hiveReady = true;
        await HomeFeedCache.instance.warmUp();
        // HomeFeedCache 自己把「不可用」当成「没有缓存」处理。
      }),
      // 榜单缓存同理：开箱失败只是退化为每次现拉。
      optional(() async {
        RankCache.hiveReady = true;
        await RankCache.instance.warmUp();
        // RankCache 自己把「不可用」当成「没有缓存」处理。
      }),
      // 离线缓存的记录箱：播放器的离线命中只在 box 就绪时才查
      // （避免运行中途首次 openBox 失败产生游离异步错误）。可选数据，失败
      // 只退化为「本会话不查离线」。
      optional(HiveDramaDownloadStore.instance.warmUp),
      // 听书音频离线记录箱：与短剧箱分开，同样只在就绪时才查离线命中。
      optional(HiveAudioDownloadStore.instance.warmUp),
      // The reader uses local defaults until the controller signals readiness.
      // Recovery and retention cleanup must not delay the shell's first frame.
      optional(AiReadingController.instance.init),
    ]),
  );

  await Future.wait<void>([
    // Load before interactive pages mount, so a saved opt-out applies at launch.
    optional(HapticPreferences.instance.load),
    StartupFailure.run(StartupStage.history, LibraryStore.instance.init),
    StartupFailure.run(StartupStage.shelf, ShelfStore.instance.init),
    // 书架分组与视图偏好都在书架数据之后装配：页面首帧就能读到版式，
    // 分组只在就绪后参与筛选（未就绪时读 API 安全降级）。两者都是可选数据，
    // 打不开时页面退化为「全部 / 默认版式」而不是拖住启动。
    optional(ShelfGroupStore.instance.init),
    optional(ShelfViewStore.instance.load),
    optional(ClassicShelfHeaderPreferences.instance.load),
    // 短剧 feed 的 点赞 也是可选本地数据，与书架同一处理：开箱失败不能让
    // 启动失败，否则一个纯装饰性的集合会拖住短剧页之外的所有功能。
    optional(() async {
      await DiggStore.instance.init();
      // DiggStore 自己把「不可用」当成「没有点赞」处理（见 _openBox）。
    }),
    // 「上滑查看更多视频」的一次性标记同样是可选数据：读不到就当没弹过，
    // 弹一次的语义退化成「本次启动弹一次」也不能拖住启动。
    optional(() async {
      await SwipeGuideStore.instance.init();
      // SwipeGuideStore 自己把「不可用」当成「未显示」处理。
    }),
    // 官方播放页开关（PlayerBottomStyleConfig / 清屏反转 / 横屏锁）随同一份
    // 运行时配置读取；读不到就用默认值，不能拖住启动。
    PlayerStyleConfig.load(),
    // 官方播放页字号档（jk3/b 的 SP）同理：读失败回标准档，不拖启动。
    ShortSeriesFontScale.load(),
    // 解码器偏好必须先进内存：`NativePlayer.create` 在起播路径上直接读它，
    // 不能在那里再 await 读盘（见 DecoderPreferenceCache 的说明）。
    optional(DecoderPreferenceCache.load),
    // 播放器独立音量同理：起播与解除静音直接读内存里的档位。
    optional(PlayerPanelPreferences.loadVolumeLevel),
    if (isMediaDesktop) optional(DesktopListeningVolume.load),
    // 书源/插件是启动后同步分发路径的输入（自动打开上次阅读、书架条目
    // 分类），必须等 init 完成再挂载 RootShell，避免首帧按空列表误判。
    optional(PluginManager.instance.init),
    optional(LegadoSourceStore.instance.init),

    // 主题样式与 SharedPreferences 一并并行：两者都是启动链上的必要项，
    // 不该排在并行段之后串行等。prefs 读失败即启动失败(失败页 + 重试);
    // 样式 store 是可选外观偏好,内部吞错,读失败只回落默认外观(#421)。
    spFuture,
    optional(() async => TabletPreferences.instance.load(await spFuture)),
    themeStyleFuture,
  ]);
  unawaited(optional(AudioPreferences.instance.load));
  // Until the saved profile loads, retain history so a startup write cannot
  // turn old cloud records into deletions.
  LibraryStore.instance.keepHistoryForSync = true;
  // 多端同步的网络或安全存储故障不阻塞本机阅读。旧 WebDAV 配置由统一服务只读接管，绝不在这里启动云端覆盖流程。
  unawaited(
    optional(() async {
      final sync = MultiDeviceSyncService.instance;
      await sync.initialize();
    }),
  );
  // 短剧「边看边往后缓存」的开关与集数：同一条装配链里读，避免播放页
  // 起来时还没加载完、拿默认值把用户关掉的开关又打开。
  unawaited(DramaCachePreferences.instance.load());
  // 桌面端老板键偏好与全局热键监听：可选能力，失败只退化为未启用。
  if (isMediaDesktop) {
    unawaited(
      optional(() async {
        await BossKeyPreferences.instance.load();
        await BossKeyService.instance.initialize();
        await PlaybackHotkeyService.instance.initialize();
      }),
    );
  }
  // 离线缓存的网络门（官方 onNetChangeCheck）：断网/只剩计费链路时
  // 自动暂停下载队列，半成品保留。监听失败只退化为「无自动暂停」。
  try {
    Connectivity().onConnectivityChanged.listen((results) {
      final view = foldConnectivity(results);
      DramaDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
      AudioDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
    });
  } catch (_) {
    // 监听连通性只为自动暂停下载；拿不到不构成启动失败，但值得留一条记录，
    // 否则「断网没自动暂停」会被当成下载器自己的 bug。
    AppLog.w('startup', '连通性监听注册失败，自动暂停下载不可用');
  }
  // 海报缓存的字节预算清扫：超额时删最旧的图。失败不影响任何页面。
  unawaited(PosterCache.instance.enforceBudget());
  // 小米澎湃 OS 公平运行内存：注册 TRIM/KILL 通道回调。必须在启动时构造，
  // 否则广播到达时 Dart 侧还没有处理函数，原生侧只能按“未处理”回。
  FairMemoryService.instance.init();
  final sp = await spFuture;
  await StartupFailure.run(StartupStage.sharedPreferences, () {
    // Apply the saved visibility before any shell pages mount.
    DramaFeaturePreferences.instance.load(sp);
    DramaOrientation.load(sp);
    // Load startup default page & auto-resume after drama visibility so hidden
    // entry fallback resolves cleanly on the very first shell frame.
    StartupPreferences.instance.load(sp);
    AppLocaleService.instance.loadFrom(sp);
    // Note: Optional preference schemas cannot block local data startup; see
    // .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md.
    final savedTheme = sp.get(themeModeKey);
    themeModeNotifier.value = themeModeFromName(
      savedTheme is String ? savedTheme : null,
    );
    // 墨水屏模式与深色模式同为可选偏好：读不到退化为关闭，不拖住启动。
    einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
    // OLED 纯黑与墨水屏互斥；两个旧值同时为 true 时墨水屏优先。
    oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
    final savedEffects = sp.get(effectsModeKey);
    effectsMode.value = EffectsMode.values.firstWhere(
      (mode) => mode.name == savedEffects,
      orElse: () => EffectsMode.auto,
    );
    themeTransitionEnabledNotifier.value =
        sp.get(themeTransitionEnabledKey) is bool
        ? sp.getBool(themeTransitionEnabledKey)!
        : true;
    // 播放页布局（短剧上下分屏/左右分栏）同样是可选偏好：读不到退化为
    // 沉浸式，不阻塞启动。
    PlayerLayoutPreferences.load(sp.getString(PlayerLayoutPreferences.key));
    // 短剧分区上次停在哪个频道（官方 SP `last_tab_type`）：同样只读一次，
    // 页面在 initState 同步取用，首帧不会先闪「推荐」。
    DramaChannelPreferences.load(sp);
    // 远程线路配置：同步加载避免首帧请求读到默认值。
    VpsFallbackPreferences.instance.loadFrom(sp);
  });
  if (VpsFallbackPreferences.instance.hasCustomSecretHint) {
    unawaited(VpsFallbackPreferences.instance.loadSecret());
  }
}

Future<void> _initializeHive() async {
  if (WindowsPortableProfile.enabled) {
    await Hive.initFlutter(WindowsPortableProfile.current.hive);
    return;
  }
  if (!Platform.isWindows) {
    await Hive.initFlutter();
    return;
  }

  final migration = await WindowsHiveDataMigration.prepare(
    documentsDirectory: getApplicationDocumentsDirectory,
    supportDirectory: getApplicationSupportDirectory,
  );
  await Hive.initFlutter(migration.directory.path);
  await migration.complete();
}

class FqApp extends StatefulWidget {
  const FqApp({
    super.key,
    this.initializer,
    this.backendStarter,
    this.styleStore,
  });

  /// Test seams for the real production tree. Production leaves them null:
  /// startup uses [_initializeLocalData] and the real backend, and appearance
  /// reads the device-wide [AppThemeStyleStore.instance].
  @visibleForTesting
  final Future<void> Function()? initializer;
  @visibleForTesting
  final Future<void> Function()? backendStarter;
  @visibleForTesting
  final AppThemeStyleStore? styleStore;

  @override
  State<FqApp> createState() => _FqAppState();
}

class _FqAppState extends State<FqApp> {
  AppThemeStyleStore get _styleStore =>
      widget.styleStore ?? AppThemeStyleStore.instance;
  // Official tabbar + 18dp applies on every page. Our bottom chrome is a
  // floating dock: 56 high with an 8dp gap in the classic style, 54 high with
  // a 12dp gap in the archive style (issue #478). 72 keeps the floating audio
  // pill clear of both; the desktop shell has no bottom bar.
  final _audioRoutes = AudioFloatingRoutes(
    defaultBottomInset: isWindowsDesktop ? 0 : 72,
  );
  final _desktopRoutes = DesktopRouteObserver();
  final _systemInsets = SystemBottomInsetController();
  final _displaySafeArea = DisplaySafeAreaController();
  // Desktop fullscreen reparents the content; keep the playback owner alive.
  final _audioScopeKey = GlobalKey();
  final _navigatorKey = isMediaDesktop
      ? DesktopPlatform.navigatorKey
      : GlobalKey<NavigatorState>();
  final _localDataReady = Completer<void>();
  bool _lastMaterialEink = einkModeNotifier.value;

  @override
  void initState() {
    super.initState();
    AiRequestForeground.onOpen = _aiTaskRoutes.open;
  }

  final _aiTaskRoutes = AiTaskRoutes();

  Future<void> _initializeData() async {
    await (widget.initializer ?? _initializeLocalData)();
    if (!_localDataReady.isCompleted) _localDataReady.complete();
  }

  Future<RecentListen?> _loadRecentListenWhenReady() async {
    // Keep the Navigator and playback owner mounted during startup/retries,
    // but read history only after the local stores have opened successfully.
    await _localDataReady.future;
    if (!mounted) return null;
    return loadRecentListen();
  }

  @override
  void dispose() {
    if (AiRequestForeground.onOpen == _aiTaskRoutes.open) {
      AiRequestForeground.onOpen = null;
    }
    if (!_localDataReady.isCompleted) _localDataReady.complete();
    BackendService.instance.cancelStartupTimeout();
    _audioRoutes.dispose();
    _systemInsets.dispose();
    _displaySafeArea.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: einkModeNotifier,
          builder: (context, eink, _) {
            return ValueListenableBuilder<bool>(
              valueListenable: oledModeNotifier,
              builder: (context, oled, _) {
                // 墨水屏强制浅色纯黑白：深色反白在墨水屏上残影最重。
                final effectiveMode = eink ? ThemeMode.light : mode;
                return ListenableBuilder(
                  listenable: Listenable.merge([
                    _styleStore,
                    themeTransitionEnabledNotifier,
                    softwareGpuRenderingNotifier,
                    effectsMode,
                    lowRamDevice,
                    AppLocaleService.instance.preference,
                    AppLocaleService.instance.dictionaryRevision,
                  ]),
                  builder: (context, _) {
                    final lite = useLightEffects;
                    // E-ink also suppresses the transition when leaving it.
                    final suppressThemeTween =
                        eink ||
                        lite ||
                        _lastMaterialEink ||
                        themeTransitionEnabledNotifier.value;
                    _lastMaterialEink = eink;
                    return MaterialApp(
                      navigatorKey: _navigatorKey,
                      navigatorObservers: [
                        _audioRoutes,
                        _aiTaskRoutes,
                        _displaySafeArea,
                        if (isWindowsDesktop) _desktopRoutes,
                      ],
                      builder: (context, child) {
                        final palette = HomePalette.of(context);
                        final playback = AudioPlaybackScope(
                          key: _audioScopeKey,
                          navigatorKey: _navigatorKey,
                          recentListen: _loadRecentListenWhenReady,
                          child: TabletLayout(
                            preference: TabletPreferences.instance.enabled,
                            child: child ?? const SizedBox.shrink(),
                          ),
                        );
                        // One live presentation scope above the root Navigator,
                        // so pushed routes, nested Navigators and every Overlay
                        // entry read the same discrete style. It is installed in
                        // the builder (not in a page) on purpose; see
                        // [AppUiScope].
                        // Keep a stable bottom navigation-bar floor above the
                        // Navigator and root Overlay so bottom bars never jump
                        // when immersive pages hide/restore system bars. Placed
                        // inside the softwareGpu MediaQuery so disableAnimations
                        // is preserved.
                        Widget app = StableSystemInsetsScope(
                          controller: _systemInsets,
                          child: LiquidThemeReveal(
                            brightness: Theme.of(context).brightness,
                            enabled:
                                themeTransitionEnabledNotifier.value && !lite,
                            eink: eink,
                            child: AppUiScope(
                              store: _styleStore,
                              child: AnnotatedRegion<SystemUiOverlayStyle>(
                                // Routes without an AppBar need a live fallback above
                                // the Navigator; the covered root route cannot paint
                                // its style. Reader/video annotations still override
                                // this default.
                                value:
                                    (palette.dark
                                            ? SystemUiOverlayStyle.light
                                            : SystemUiOverlayStyle.dark)
                                        .copyWith(
                                          statusBarColor: palette.canvas,
                                          systemNavigationBarColor:
                                              palette.canvas,
                                          systemNavigationBarDividerColor:
                                              palette.canvas,
                                          systemNavigationBarIconBrightness:
                                              palette.dark
                                              ? Brightness.light
                                              : Brightness.dark,
                                        ),
                                child: DisplaySafeArea(
                                  controller: _displaySafeArea,
                                  child: AudioFloatingRouteScope(
                                    routes: _audioRoutes,
                                    child: isWindowsDesktop
                                        ? DesktopAppFrame(child: playback)
                                        : playback,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                        app = EffectMediaQuery(
                          disableAnimations:
                              lite || MediaQuery.disableAnimationsOf(context),
                          child: PerformanceScope(
                            preferences: PerformancePreferences(enabled: lite),
                            explicitReduceMotion:
                                lite || MediaQuery.disableAnimationsOf(context),
                            child: app,
                          ),
                        );
                        return AppLockGate(child: app);
                      },
                      onGenerateTitle: (context) =>
                          AppLocalizations.of(context).appTitle,
                      debugShowCheckedModeBanner: false,
                      // OLED 纯黑只在深色下生效（浅色时 createTheme 直接忽略）。
                      theme: _theme(
                        Brightness.light,
                        eink: eink,
                        oled: oled,
                        style: _styleStore.value,
                      ),
                      darkTheme: _theme(
                        Brightness.dark,
                        eink: eink,
                        oled: oled,
                        style: _styleStore.value,
                      ),
                      themeMode: effectiveMode,
                      // The old-theme snapshot owns the reveal. Never blend the
                      // live target underneath it; disabled keeps the old path.
                      themeAnimationDuration: suppressThemeTween
                          ? Duration.zero
                          : kThemeAnimationDuration,
                      locale: AppLocaleService.instance.materialLocale,
                      supportedLocales: AppLocalizations.supportedLocales,
                      localeResolutionCallback: AppLocaleService.resolveLocale,
                      localizationsDelegates: const [
                        AppLocalizations.delegate,
                        ...GlobalMaterialLocalizations.delegates,
                      ],
                      home: AppBootstrap(
                        backendStarter:
                            widget.backendStarter ??
                            BackendService.instance.start,
                        initializer: _initializeData,
                        child: RootShell(backendStarter: widget.backendStarter),
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  ThemeData _theme(
    Brightness brightness, {
    bool eink = false,
    bool oled = false,
    AppThemeStyle style = AppThemeStyle.archive,
  }) => AppTheme.createTheme(
    brightness,
    einkMode: eink,
    oledMode: oled,
    style: style,
    package: _styleStore.selectedPackage,
  );
}

/// Opens local data before any page can access LibraryStore's boxes. Failed
/// initialization is retryable without clearing or replacing the user's data.
/// See .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
///
/// When [backendStarter] is provided, the backend starts concurrently with
/// local-data init instead of waiting for it (the two chains are independent:
/// the backend only needs the asset bundle + app dir, never Hive/SharedPrefs
/// stores). The backend future is deliberately NOT awaited here: RootShell
/// awaits the same shared future (BackendService.start is idempotent) and
/// owns backend-error UI. When null (widget tests), no backend starts here.
class AppBootstrap extends StatefulWidget {
  final Widget child;
  final Future<void> Function()? initializer;
  final Future<void> Function()? backendStarter;

  const AppBootstrap({
    super.key,
    required this.child,
    this.initializer,
    this.backendStarter,
  });

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  bool _initializing = false;
  bool _ready = false;
  bool _failed = false;
  StartupStage? _failedStage;
  String _failureDiagnostics = '';
  Future<void>? _backendFuture;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (_initializing || _ready) return;
    setState(() {
      _initializing = true;
      _failed = false;
    });
    // Start the backend before awaiting local data (see class doc): the
    // two chains run concurrently; a retry must not start it twice.
    _backendFuture ??= widget.backendStarter?.call();
    // Attach a no-op error handler so a backend failure is never reported
    // as an unhandled async error if RootShell never mounts to await the
    // same future (e.g. local-data init keeps failing). RootShell awaiting
    // the original future still observes the error.
    unawaited(_backendFuture?.then<void>((_) {}, onError: (_) {}));
    try {
      await (widget.initializer ?? _initializeLocalData)();
      if (mounted) {
        setState(() => _ready = true);
        final warning = WindowsHiveDataMigration.takePendingUserWarning();
        if (warning != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(
                content: Text(warning),
                duration: const Duration(seconds: 10),
              ),
            );
          });
        }
      }
    } catch (error, stack) {
      final failure = error is StartupFailure ? error : null;
      AppLog.e(
        'startup',
        '本地数据初始化失败，阶段：${failure?.stage.label ?? '未知'}',
        error: failure?.cause ?? error,
        stack: stack,
      );
      if (mounted) {
        setState(() {
          _failed = true;
          _failedStage = failure?.stage;
          _failureDiagnostics = formatLogLines(
            AppLog.instance.entries
                .where((entry) => entry.tag == 'startup' || entry.tag == 'keys')
                .toList()
                .reversed
                .take(20)
                .toList(),
          );
        });
      }
    } finally {
      _initializing = false;
    }
  }

  void _retry() {
    if (_initializing || _ready) return;
    SecureKeyProvider.instance.retryFailedLoads();
    _initialize();
  }

  Future<void> _copyDiagnostics() async {
    try {
      await Clipboard.setData(ClipboardData(text: _failureDiagnostics));
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已复制诊断，请粘贴到问题反馈中')));
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('复制失败，请重试或长按下方日志复制')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    if (_failed) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.triangle_alert,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 16),
                    const Text('无法读取本地数据'),
                    const SizedBox(height: 8),
                    Text(
                      _failedStage?.hint ?? '本地数据初始化失败，请重试；若仍失败，请提供应用日志。',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      alignment: WrapAlignment.center,
                      children: [
                        OutlinedButton(
                          onPressed: _retry,
                          child: const Text('重试'),
                        ),
                        TextButton(
                          onPressed: _copyDiagnostics,
                          child: const Text('复制诊断'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text('诊断日志（可长按复制）'),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      height: 240,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        child: SelectableText(
                          _failureDiagnostics,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    // 成功路径不再整屏「转圈 + 文案」：本地数据就绪前用首页骨架占住版式。
    // 骨架屏的价值正是让真卡片落位时不跳，而一句「正在读取本地数据…」配
    // 转圈只会让人读成应用卡住。提示语留给失败路径——那一屏必须说清
    // 「没读到」并给出重试（#318）。
    return Scaffold(
      body: SafeArea(
        child: Semantics(
          // 骨架是纯形状，读屏用户拿不到任何加载提示：旧实现有一句
          // 「正在读取本地数据…」，这里把它降级成无障碍标签——文案不再占屏，
          // 但状态仍然说得出。
          label: '正在读取本地数据…',
          liveRegion: true,
          child: ExcludeSemantics(
            child: CustomScrollView(
              // 滚动物理跟真实首页一致，否则骨架 → 首页时手感会变一次。
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              slivers: [
                SliverToBoxAdapter(
                  // 骨架自带的脉动保留：它在说「还在加载」，而不是界面卡住。
                  //
                  // 代价是「本地数据未就绪」态没有静止的一帧——测试里不能靠
                  // `pumpAndSettle()` 等它停下来（会卡到超时），要用有界推进
                  // 推到目标出现为止（见 test/support/pump_until.dart 的
                  // pumpUntilFound）。
                  child: AppStyleTokens.of(context).isClassic
                      ? const ClassicHomeSkeleton(
                          loadingStatus: '正在准备首页…',
                          showLoadingStatus: true,
                        )
                      : const HomeSkeleton(
                          loadingStatus: '正在准备首页…',
                          showLoadingStatus: true,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  final Future<void> Function()? backendStarter;

  @visibleForTesting
  final DateTime Function()? now;
  @visibleForTesting
  final VoidCallback? onExitApp;
  @visibleForTesting
  final Future<bool> Function(BuildContext context)? autoOpenLastReadLauncher;

  const RootShell({
    super.key,
    this.backendStarter,
    this.now,
    this.onExitApp,
    this.autoOpenLastReadLauncher,
  });

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> with TickerProviderStateMixin {
  static const _exitBackWindow = Duration(seconds: 2);

  late int _index = StartupPreferences.instance.resolveDefaultPage().tabIndex;
  bool _legacyNoticeScheduled = false;
  bool _autoOpenLastReadScheduled = false;
  DateTime? _lastBackPressedAt;
  final RootBackCoordinatorController _backCoordinator =
      RootBackCoordinatorController();

  /// 页面滑动过渡动画：dock 点击 / 拖动松手 / 页面回调统一经 [_selectTab]
  /// 驱动。页面用 Stack + Transform.translate 按动画值平移（与 PageView
  /// 的滑动观感一致），但挂载时机完全可控——首次访问的目标页先在静止帧
  /// 挂载完，再启动滑动，页面构建不会冻住滑动中的 dock 高亮。
  ///
  /// Created on first use: Flutter-OH 3.44 asserts when a ticker is first
  /// created inside [dispose], e.g. when the shell never switched tabs.
  AnimationController? _pageMotionController;
  AnimationController get _pageMotion =>
      _pageMotionController ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 260),
      )..value = 1;

  /// 滑动动画的起点页码（可为小数：打断上一次动画时从当前显示位置继续）。
  late double _pageFrom = _index.toDouble();

  /// 首次访问延迟挂载的目标页：静止帧里先挂载（不 Offstage 但 Transform
  /// 放在屏外），挂载帧结束后清除并启动滑动。
  int? _premount;

  /// 预挂载世代令牌：每次实际切换自增，使待执行的预挂载 post-frame 回调
  /// 失效——同帧多次选择时只有最新一次生效，过期回调不得覆盖 _index。
  int _premountGeneration = 0;

  /// 已挂载过的 tab。未访问的页不进 Stack，避免跨多页切换把沿途页面
  /// （短剧视频流等）全部提前挂载。
  late final Set<int> _visitedTabs = {_index};

  /// 页面 widget 缓存：避免 AnimatedBuilder 每帧重建 widget 对象。
  /// State 由框架保活，缓存的 widget 只是配置描述，不影响主题等
  /// inherited 依赖的正常更新。
  final Map<int, Widget> _tabCache = {};

  /// 首页 feed 的滚动控制器，由壳层持有以便底部栏触发回顶部。
  final ScrollController _homeScroll = ScrollController();

  bool _libraryEditing = false;

  void _onLibraryEditingChanged(bool editing) {
    if (!editing) _dockAutoHide.reveal();
    setState(() => _libraryEditing = editing);
  }

  /// 底栏滚动自动隐藏状态（对齐 PiliPlus）：body 的用户拖动驱动，
  /// bottomNavigationBar 经 [DockAutoHideSlide] 滑入滑出，切 tab 强制露出。
  ///
  /// 这套接线在 `331c58e0`（PR #429 整合）里整段丢失过，widget 与
  /// dock_auto_hide_test 一直留着、三条壳层用例却被改成了「底栏常驻」
  /// 守卫（#385/#386 也一直开着），于是按“合并事故”恢复。
  ///
  /// 短路探针：
  /// - 桌面平台：Flutter 会把 PointerScrollEvent 转成
  ///   UserScrollNotification，鼠标滚轮每格都让 dock 抖一下；PiliPlus 只有
  ///   Android/iOS，滚轮语义不同，直接禁用。
  /// - 墨水屏：局部刷新代价高，dock 显隐跳变会看到明显残影，完全禁用。
  final DockAutoHide _dockAutoHide = DockAutoHide(
    disabledProbe: () =>
        isWindowsDesktop || isLinuxDesktop || einkModeNotifier.value,
  );

  /// 盖在 RootShell 之上的路由的动画监听：子路由 pop 回 RootShell 时把
  /// dock 强制露出（对齐 PiliPlus 的 didPopNext）。
  /// 约定与 [VideoPlayerChrome] 一致：不引入全局 RouteObserver，而是订阅
  /// 本页的 secondaryAnimation，测试里裸 MaterialApp 也能生效。
  late final DockRouteReveal _dockReveal = DockRouteReveal(_dockAutoHide);

  /// 上一次「重复点击底部首页 tab」的时间，用于 800ms 防抖。
  ///
  /// 官方对重复点击用 `throttleFirst(800L, MILLISECONDS)`
  /// （BookshelfVideoMultiTabFragment.java:101）。
  DateTime? _lastHomeTabRepeatAt;

  /// 底部 tab 被选中。重复点当前 tab 时回到首页顶部。
  ///
  /// 官方把它放在底部栏而不是页内：`onBottomTabRepeatClick()` 转发到当前
  /// fragment，最终是 `scrollToPosition(0)`（BookshelfVideoTabFragment.java:247）。
  /// 首页头部是普通 sliver（不是折叠 AppBar），把 offset 归零即等价，吸顶的
  /// 分类栏会自己重新吸住。
  void _selectTab(int index) {
    if (index == 1 && !DramaFeaturePreferences.visible) return;
    _lastBackPressedAt = null;
    // 切 tab 是「回到入口」的明确动作：dock 收起时用户够不到它，必须在
    // 这类操作里无条件露出（与 DockAutoHide.reveal 的约定一致）。
    _dockAutoHide.reveal();
    if (index != _index) {
      FrameStats.mark('shell tab $index');
      // 先广播可见性：页面据此暂停/恢复播放器与定时器，不靠 TickerMode 翻转
      // 触发整页重建。
      shellVisibleTab.value = index;
      // 任何实际切换都使待执行的预挂载回调失效，防止过期回调覆盖新选择。
      final generation = ++_premountGeneration;
      if (_visitedTabs.contains(index) ||
          einkModeNotifier.value ||
          MediaQuery.disableAnimationsOf(context)) {
        // 已访问过 / eink / 减弱动态效果：目标页已挂载（或不需要动画），
        // 直接切换，不走预挂载帧。
        final from = _currentPage();
        setState(() {
          _index = index;
          _premount = null;
          _visitedTabs.add(index);
        });
        _startPageMotion(from, index);
        return;
      }
      // 首次访问：先在静止帧把目标页挂载完（不 Offstage 但 Transform
      // 放在屏外，页面还停在旧 tab、dock 高亮未动），挂载帧结束后再
      // 同步启动页面滑动与 dock 弹簧。页面构建的开销发生在动画开始前
      // 而不是滑动中段，dock 高亮不会被冻结在中途项上再跳变。
      setState(() {
        _visitedTabs.add(index);
        _premount = index;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _premountGeneration) return;
        final from = _currentPage();
        setState(() {
          _index = index;
          _premount = null;
        });
        _startPageMotion(from, index);
      });
      return;
    }
    if (index != 0) return; // 只有首页有 feed 需要回顶
    final now = DateTime.now();
    final last = _lastHomeTabRepeatAt;
    if (last != null && now.difference(last).inMilliseconds < 800) return;
    _lastHomeTabRepeatAt = now;
    if (!_homeScroll.hasClients) return;
    // 官方是瞬间跳转（scrollToPosition(0)），没有动画。
    _homeScroll.jumpTo(_homeScroll.position.minScrollExtent);
  }

  /// 启动页面滑动：与 dock 高亮的弹簧滑动同帧开始、同起同终。
  /// [from] 必须在 setState 改变 [_index] 之前捕获（否则起点=终点，
  /// 动画无效）。eink / 系统减弱动态效果不做动画，直接落位。
  void _startPageMotion(double from, int index) {
    if (einkModeNotifier.value || MediaQuery.disableAnimationsOf(context)) {
      _pageMotion.value = 1;
      _pageFrom = index.toDouble();
      return;
    }
    _pageFrom = from;
    _pageMotion.forward(from: 0);
  }

  /// 当前显示的连续页码（动画中为小数，静止时等于 [_index]）。
  double _currentPage() =>
      _pageFrom +
      (_index - _pageFrom) * Curves.easeOutCubic.transform(_pageMotion.value);

  Widget _tabChild(int index) =>
      _tabCache.putIfAbsent(index, () => _buildTabChild(index));

  Widget _buildTabChild(int index) {
    switch (index) {
      case 0:
        return HomePage(
          scrollController: _homeScroll,
          cueLoader: ApiClient.instance.searchCue,
        );
      case 1:
        // iOS 首版没有原生播放器实现：把短剧页换成「暂不支持」占位，
        // 避免进入播放页时触发缺失的 fqapp/native_player 通道。
        return supportsVideoPlayback
            ? const PluginDramaTabPage()
            : const UnsupportedFeaturePage(
                icon: LucideIcons.clapperboard,
                title: '短剧暂不支持',
                description: '当前平台没有内置视频播放器。搜书、书架和阅读可以正常使用。',
              );
      case 2:
        // 空书架上的「去书城找书」切回首页 tab；收藏空态的「找短剧」
        // 切到短剧 tab。
        return LibraryPage(
          onEditingChanged: _onLibraryEditingChanged,
          onBrowse: () => _selectTab(0),
          onFindDrama: DramaFeaturePreferences.visible
              ? () => _selectTab(1)
              : null,
        );
      default:
        return const MinePage();
    }
  }

  String? _backendError;

  @override
  void initState() {
    super.initState();
    // 短剧频道在推荐（视频流）与浅色页之间切换时，悬浮 dock 和系统导航栏
    // 要跟着换肤，所以停在壳层的 build 里监听。
    dramaLightPageNotifier.addListener(_onDramaChromeChanged);
    PluginManager.instance.addListener(_onDramaChromeChanged);
    LegadoSourceStore.instance.addListener(_onDramaChromeChanged);
    // 墨水屏切换后重建壳层:部分子组件据此降级动效。
    einkModeNotifier.addListener(_onEinkModeChanged);
    // 初始可见页：页面据此决定是否暂停播放器/定时器。
    if (isWindowsDesktop) {
      desktopTab.value = _index;
    }
    shellVisibleTab.value = _index;
    DramaFeaturePreferences.visibility.addListener(_onDramaFeatureChanged);
    _scheduleAutoOpenLastRead();
    _startBackend();
  }

  void _scheduleAutoOpenLastRead() {
    if (_autoOpenLastReadScheduled ||
        !StartupPreferences.instance.autoOpenLastRead.value) {
      return;
    }
    _autoOpenLastReadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _backendError != null) return;
      if (ModalRoute.of(context)?.isCurrent != true) return;
      unawaited((widget.autoOpenLastReadLauncher ?? openLastReadBook)(context));
    });
  }

  void _onRootPopInvoked(bool didPop, Object? _) {
    if (didPop || !isAndroidPlatform) return;
    if (_backCoordinator.shouldYield()) {
      _lastBackPressedAt = null;
      return;
    }
    final now = (widget.now ?? DateTime.now)();
    final previous = _lastBackPressedAt;
    if (previous != null && now.difference(previous) <= _exitBackWindow) {
      _lastBackPressedAt = null;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      (widget.onExitApp ?? SystemNavigator.pop)();
      return;
    }
    _lastBackPressedAt = now;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        key: ValueKey('root-exit-confirm-snackbar'),
        content: Text('再按一次退出应用'),
        duration: _exitBackWindow,
      ),
    );
  }

  void _onDramaChromeChanged() {
    if (mounted) setState(() {});
  }

  void _onEinkModeChanged() {
    // 墨水屏开启时 dock 必须常驻（见 _dockAutoHide 的 disabledProbe）：
    // 切換前若正处于收起态，不主动 reveal 就会永远停在屏幕外。
    if (einkModeNotifier.value) _dockAutoHide.reveal();
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 子路由（详情页等）pop 回 RootShell 时把 dock 强制露出：离开前 dock
    // 可能已被滚动手势收起，但用户直觉上认为「回到入口页 dock 应该可见」。
    _dockReveal.attach(context);
  }

  /// 壳层 body 冒泡上来的用户拖动 → 底栏收起/露出。
  ///
  /// 横轴（频道 pager、卡片横排）由控制器忽略；平台与墨水屏的短路在
  /// disabledProbe 里。返回 false 让通知继续上冒，不影响既有消费者。
  bool _onShellUserScroll(UserScrollNotification notification) {
    _dockAutoHide.handleUserScroll(notification);
    return false;
  }

  void _onDramaFeatureChanged() {
    if (!mounted) return;
    final enabled = DramaFeaturePreferences.visible;
    if (!enabled && desktopTab.value == 1) desktopTab.value = 0;
    setState(() {
      _tabCache.remove(2);
      if (enabled) return;
      _visitedTabs.remove(1);
      _tabCache.remove(1);
      if (_index == 1 || _premount == 1) {
        ++_premountGeneration;
        if (_index == 1) {
          _index = 0;
          // 默认启动页可能就是短剧，此时首页还没挂载。
          _visitedTabs.add(_index);
        }
        _premount = null;
        _pageFrom = _index.toDouble();
        _pageMotion.value = 1;
        shellVisibleTab.value = _index;
      }
    });
  }

  Future<void> _startBackend() async {
    setState(() {
      _backendError = null;
    });
    try {
      await (widget.backendStarter ?? BackendService.instance.start)();
      if (WindowsPortableProfile.enabled) {
        await WidgetsBinding.instance.endOfFrame;
        await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
        if (!mounted ||
            !BackendService.instance.isRunning ||
            !LibraryStore.instance.isInitialized ||
            !ShelfStore.instance.isReady) {
          throw StateError('便携版启动检查未完成');
        }
        WindowsPortableProfile.current.confirm();
      }
      // 成功路径不再有整屏闸门，界面不需要为此重建；只有失败才要换屏。
      if (mounted) _scheduleLegacyUiNotice();
    } catch (e) {
      if (mounted) {
        setState(() {
          _backendError = '$e';
        });
      }
    }
  }

  void _scheduleLegacyUiNotice() {
    if (_legacyNoticeScheduled) return;
    _legacyNoticeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_maybeShowLegacyUiNotice());
    });
  }

  Future<void> _maybeShowLegacyUiNotice() async {
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        !await LegacyUiNotice.shouldShow()) {
      return;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    // Mark before showing: if the process is killed while the dialog is on
    // screen, the next launch must not show it again.
    await LegacyUiNotice.markSeen();
    if (!mounted) return;
    final goToTheme = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('界面UI已升级'),
        content: const Text('新版默认使用档案界面。想继续使用经典界面，可以到「设置 → 主题」切换。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('去设置'),
          ),
        ],
      ),
    );
    if (!mounted || goToTheme != true) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ThemePage()));
  }

  Future<void> _resetProxyAndRetry() async {
    setState(() => _backendError = null);
    try {
      await NetworkProxyPreferences.instance.save(const NetworkProxyConfig());
      if (mounted) await _startBackend();
    } catch (_) {
      if (mounted) setState(() => _backendError = '代理配置保存失败，请重试。');
    }
  }

  @override
  void dispose() {
    dramaLightPageNotifier.removeListener(_onDramaChromeChanged);
    PluginManager.instance.removeListener(_onDramaChromeChanged);
    LegadoSourceStore.instance.removeListener(_onDramaChromeChanged);
    einkModeNotifier.removeListener(_onEinkModeChanged);
    DramaFeaturePreferences.visibility.removeListener(_onDramaFeatureChanged);
    _dockReveal.detach();
    _homeScroll.dispose();
    _dockAutoHide.dispose();
    _pageMotionController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 后端起不来时保留整屏错误页：原因、重试与服务面板入口都必须在。
    // 本地服务没起来时用户仍要能进离线阅读、查服务面板、或重置代理再试
    // （#318 只动成功路径的等待提示）。
    if (_backendError != null) return _backendFailureView(context);
    // 成功路径不再整屏遮罩：壳层与首页立刻出现，本地服务在后台静默启动，
    // 等待反馈交给首页自己的骨架。核心就绪后数据直接落位，用户无需重试
    // （传输层会把启动期间的请求排队到核心就绪为止）。
    if (isWindowsDesktop) {
      return ValueListenableBuilder<int>(
        valueListenable: desktopTab,
        builder: (context, index, _) {
          AudioFloatingRouteScope.configure(context, hidden: index == 1);
          return LazyIndexedStack(
            index: index,
            children: [
              HomePage(cueLoader: ApiClient.instance.searchCue),
              if (DramaFeaturePreferences.visible)
                const PluginDramaTabPage()
              else
                const SizedBox.shrink(),
              LibraryPage(
                onBrowse: () => desktopTab.value = 0,
                onFindDrama: DramaFeaturePreferences.visible
                    ? () => desktopTab.value = 1
                    : null,
              ),
              const MinePage(),
            ],
          );
        },
      );
    }
    final tablet = TabletLayout.activeOf(context);
    final showDrama = DramaFeaturePreferences.visible;
    AudioFloatingRouteScope.configure(
      context,
      hidden: _index == 1,
      bottomInset: tablet ? 0 : null,
    );
    final palette = HomePalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isDramaTab = _index == 1;
    // 短剧的推荐频道压在全屏视频流上，dock 用深色玻璃；看剧/漫剧/最近/收藏
    // 是浅色页，dock 跟主题走，否则浅色外观下页面是奶白、dock 还是黑的。
    final dramaOnVideo =
        isDramaTab && usingDefaultBookSource && !dramaLightPageNotifier.value;
    // 系统导航栏（Android 底部系统自绘的那条）按当前画布取色。Flutter 的
    // light / dark 两套预设都把它写成纯黑底 + 白图标，浅色页面下会在最底部
    // 留一条突兀的黑带；短剧只有视频流（推荐）背后是视频，仍用黑。
    final lightSystemIcons = dramaOnVideo || isDark;
    return RootBackCoordinator(
      controller: _backCoordinator,
      child: PopScope<Object?>(
        canPop: !isAndroidPlatform,
        onPopInvokedWithResult: _onRootPopInvoked,
        child: Scaffold(
          extendBody: true,
          // 状态栏图标亮度挂在壳层、按选中 tab 切换：短剧页是黑底视频流（官方
          // SeriesMallFragment 的透明顶栏直接压在 feed 上），深色图标在黑底上
          // 整条状态栏都看不见，必须浅色；其余三页浅色底用深色。样式放壳层而不是
          // 各页内部，是因为 IndexedStack 里未选中的页不参与绘制，页内
          // AnnotatedRegion 切走后会残留上一个页的样式。
          body: AnnotatedRegion<SystemUiOverlayStyle>(
            value:
                (lightSystemIcons
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark)
                    .copyWith(
                      // 状态栏显式铺成画布色：透明状态栏在 Android 10+ 会被系统
                      // 叠一层对比度黑纱，奶白画布会被压成灰带。短剧视频流仍透明。
                      statusBarColor: dramaOnVideo
                          ? Colors.transparent
                          : palette.canvas,
                      systemNavigationBarColor: dramaOnVideo
                          ? Colors.black
                          : (!tablet && palette.isMinimal
                                ? palette.surface
                                : palette.canvas),
                      systemNavigationBarDividerColor: dramaOnVideo
                          ? Colors.black
                          : (!tablet && palette.isMinimal
                                ? palette.surface
                                : palette.canvas),
                      systemNavigationBarIconBrightness: lightSystemIcons
                          ? Brightness.light
                          : Brightness.dark,
                    ),
            // 底栏滚动自动隐藏（对齐 PiliPlus）：把用户拖动方向递送给控制器。
            // 弹层与上层路由不在本壳层子树、通知不会经过这里，不会被误触发。
            child: Row(
              children: [
                if (tablet)
                  TabletNavigation(
                    selected: _index,
                    onSelected: _selectTab,
                    showDrama: showDrama,
                  ),
                Expanded(
                  key: const ValueKey('root-tab-content'),
                  child: ClipRect(
                    child: NotificationListener<UserScrollNotification>(
                      onNotification: _onShellUserScroll,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final width = constraints.maxWidth;
                          return AnimatedBuilder(
                            animation: _pageMotion,
                            builder: (context, _) {
                              final page = _currentPage();
                              return Stack(
                                key: const ValueKey('root-page-stack'),
                                fit: StackFit.expand,
                                children: [
                                  for (var i = 0; i < 4; i++)
                                    if (_visitedTabs.contains(i))
                                      KeyedSubtree(
                                        key: ValueKey('root-tab-$i'),
                                        child: Offstage(
                                          key: ValueKey('root-tab-offstage-$i'),
                                          // 静止时只显示当前页；预挂载帧额外显示目标页
                                          // （Transform 放在屏外，完成 layout 但不显示）；
                                          // 动画中显示视口范围内的页（旧页滑出 + 新页滑入）。
                                          offstage:
                                              !(i == _index ||
                                                  i == _premount ||
                                                  (_pageMotion.isAnimating &&
                                                      (i - page).abs() < 1)),
                                          child: Transform.translate(
                                            offset: Offset(
                                              (i - page) * width,
                                              0,
                                            ),
                                            // RepaintBoundary 把页面内容缓存为独立图层：
                                            // 动画期间 Transform 只移动图层（GPU 合成），
                                            // 不触发页面内容的逐帧 repaint。
                                            child: RepaintBoundary(
                                              child: TickerMode(
                                                enabled: i == _index,
                                                child: _tabChild(i),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                ],
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 上游 Wenku8 GlassDock：胶囊、拖动预览和液态玻璃选中区；短剧视频流
          // 与 OLED 纯黑下改用同色静态底板，不对每帧变化的画面做实时折射。
          //
          // DockAutoHideSlide 把底栏包成“下滚收起 / 上滑露出”（PiliPlus 同参：
          // 500ms 强调三段曲线）。收起只平移不改变槽位高度（extendBody 下内容
          // 本来就画在 dock 下方），滚动位置与安全区都不因它变化。
          bottomNavigationBar: tablet || (_index == 2 && _libraryEditing)
              ? null
              : DockAutoHideSlide(
                  hide: _dockAutoHide,
                  // 墨水屏已通过 disabledProbe 完全禁用收起；此处只保证进入 eink 时
                  // reveal 回正的过渡零帧落位，不跑 500ms 残影。
                  reduceMotion:
                      einkModeNotifier.value || usesSoftwareGpuRendering,
                  child: ShellDock(
                    selectedIndex: _index,
                    onSelected: _selectTab,
                    overVideo: dramaOnVideo,
                    staticMaterial: shellDockStaticMaterial(
                      overVideo: dramaOnVideo,
                    ),
                    showDrama: showDrama,
                  ),
                ),
        ),
      ),
    );
  }

  /// 后端启动失败时的整屏错误页。
  ///
  /// 失败路径必须说清原因并留下重试与服务面板入口：本地服务没起来时，用户
  /// 仍要能进离线阅读、查服务面板、或重置代理后再试。成功路径不再显示这层
  /// 整屏提示（#318），所以这里是唯一还会整屏接管的地方。
  Widget _backendFailureView(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.triangle_alert,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 16),
                const Text('启动失败'),
                TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CachedLibraryPage(),
                    ),
                  ),
                  icon: const Icon(LucideIcons.download),
                  label: const Text('离线阅读'),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    _backendError ?? '',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.red),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _startBackend,
                  child: const Text('重试'),
                ),
                TextButton.icon(
                  onPressed: () =>
                      Navigator.push(context, ApiServicePage.route()),
                  icon: const Icon(LucideIcons.settings),
                  label: const Text('服务面板'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      ApiServicePage.route(openVpsConfig: true),
                    );
                    if (mounted && VpsFallbackPreferences.instance.isVpsReady) {
                      unawaited(_startBackend());
                    }
                  },
                  icon: const Icon(LucideIcons.server),
                  label: const Text('配置远程线路'),
                ),
                if (isWindowsDesktop || isLinuxDesktop)
                  TextButton(
                    onPressed: _resetProxyAndRetry,
                    child: Text(isLinuxDesktop ? '重置代理为默认连接并重试' : '重置代理为直连并重试'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
