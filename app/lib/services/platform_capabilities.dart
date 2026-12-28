import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'desktop_platform.dart';

bool get supportsSystemTts => !isWindowsDesktop;

const windowsSystemTtsUnavailableMessage = 'Windows 版暂不支持系统朗读，请使用智能朗读';

void requireSystemTtsSupport() {
  if (!supportsSystemTts) {
    throw PlatformException(
      code: 'unsupported_platform',
      message: windowsSystemTtsUnavailableMessage,
    );
  }
}

/// 视频播放是否可用。
///
/// 视频依赖原生播放器：Android 走 ExoPlayer 平台通道（`fqapp/native_player`），
/// 桌面与 iOS 走进程内的 media_kit —— iOS 没有原生播放器通道，由
/// `IosPlatform` 把它接到 Dart 侧，能力等同桌面版(没有悬浮窗与画中画)。
bool get supportsVideoPlayback =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.ohos ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        isWindowsDesktop ||
        isMacOSDesktop);

/// Whether the platform supports picking an entire folder for batch local book
/// import (`ACTION_OPEN_DOCUMENT_TREE` on Android, `getDirectoryPath` on desktop;
/// `file_selector_ios` does not implement `getDirectoryPath`). HarmonyOS phones
/// open a folder picker, but tapping a folder only enters it, so nothing can be
/// chosen; books are imported with the multi-select file picker instead.
bool get supportsLocalFolderImport =>
    !kIsWeb &&
    defaultTargetPlatform != TargetPlatform.iOS &&
    defaultTargetPlatform != TargetPlatform.ohos;
