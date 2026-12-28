import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart';
import 'dart:io';
import 'desktop_media.dart';
import 'core_library_manager.dart';
import '../src/rust/api.dart' as rust;

import '../src/rust/frb_generated.dart';

/// 初始化 flutter_rust_bridge 运行时（原生平台）。
///
/// iOS 上 Rust 核心是以**静态库**形式整体链进 App 主二进制的（iOS 不允许像
/// Android 那样从包内 dlopen `libfqapi_core.so`，见 `ios/Flutter/Debug.xcconfig`
/// 里的 `-force_load`），所以没有可 `DynamicLibrary.open()` 的文件。此路径下
/// FRB 必须走 `ExternalLibrary.process()`，从进程自身导出符号里查 Rust 入口。
///
/// 桌面从应用包内加载成品；Windows 开发测试使用仓内成品。
/// Android 由系统从 jniLibs 加载。
Future<void> initRustRuntime() async {
  final coreLibrary = CoreLibraryManager.instance;
  await coreLibrary.prepareForStartup();
  if (Platform.isIOS) {
    // iKnowHowToUseIt 是 FRB 对"静态链接 + process()"这种用法的确认开关：
    // 它要求整个 App 里只有一个用到 flutter_rust_bridge 的包（本项目满足）。
    await RustLib.init(
      externalLibrary: ExternalLibrary.process(iKnowHowToUseIt: true),
    );
  } else if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(desktopCoreLibraryPath()),
    );
  } else if (coreLibrary.activeImportedPath case final path?) {
    await RustLib.init(externalLibrary: ExternalLibrary.open(path));
  } else {
    await RustLib.init();
  }

  try {
    await coreLibrary.recordVersion(await rust.version());
  } catch (_) {
    // The FRB content-hash check is the compatibility gate. Some older
    // compatible cores may not expose a readable version string.
  }
}
