import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'app_log.dart';
import 'core_library_manager.dart';

typedef _OpenNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _Open = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _Free = void Function(Pointer<Utf8>);

String desktopCoreLibraryPath() {
  if (Platform.isMacOS) {
    return CoreLibraryManager.instance.resolveDesktopLibraryPath(
      "${File(Platform.resolvedExecutable).parent.parent.path}/Frameworks/libfqapi_core.dylib",
    );
  }
  if (Platform.isLinux) {
    return CoreLibraryManager.instance.resolveDesktopLibraryPath(
      '${File(Platform.resolvedExecutable).parent.path}/lib/libfqapi_core.so',
    );
  }
  final bundled = File(
    '${File(Platform.resolvedExecutable).parent.path}/fqapi_core.dll',
  );
  if (bundled.existsSync()) {
    return CoreLibraryManager.instance.resolveDesktopLibraryPath(bundled.path);
  }
  final version = RegExp(
    r'^version:\s*(\S+)\s*$',
    multiLine: true,
  ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!;
  return CoreLibraryManager.instance.resolveDesktopLibraryPath(
    File('prebuilt/core/fqapi_core-$version-windows-x64.dll').absolute.path,
  );
}

/// The core library media FFI should open, or `null` on iOS.
///
/// iOS links the Rust core into the app binary (`-force_load` in
/// `ios/Flutter/Debug.xcconfig`), so there is no library file to open. Resolve
/// the desktop path only on platforms that actually ship one: on Windows the
/// fallback reads `pubspec.yaml`, which does not exist inside an iOS app
/// bundle.
///
/// [onIOS] exists so the platform decision is testable on desktop hosts.
String? desktopMediaLibraryPath({bool? onIOS}) =>
    (onIOS ?? Platform.isIOS) ? null : desktopCoreLibraryPath();

/// 打开 Rust 核心所在的动态库。
///
/// iOS 上 Rust 核心是静态库(`-force_load` 链进主二进制,见
/// `ios/Flutter/Debug.xcconfig`),没有可 `DynamicLibrary.open()` 的文件,短剧/
/// 听书这类 `encrypt_info` 媒体必须从进程自身导出符号里查入口
/// (`-Wl,-export_dynamic` + `DEAD_CODE_STRIPPING=NO` 保证存在),与
/// `rust_bootstrap_io.dart` 的 FRB 初始化走同一条路。
DynamicLibrary _coreLibrary(String? path) {
  if (path == null) {
    assert(Platform.isIOS, 'desktop media core library path is missing');
    return DynamicLibrary.process();
  }
  return DynamicLibrary.open(path);
}

/// A failed media session open. [message] is a fixed user-facing string from
/// the native core; it never carries the URL or key.
class DesktopMediaException implements Exception {
  const DesktopMediaException(
    this.message, {
    this.kind = 'other',
    this.httpStatus,
  });

  final String message;

  /// connect / timeout / http / range / file / decrypt / other.
  final String kind;
  final int? httpStatus;

  /// The Media3 `PlaybackException` code with the same meaning, so desktop
  /// failures reach the same [PlaybackIssue] texts as Android ones.
  int? get errorCode => switch (kind) {
    'connect' => 2001, // IO_NETWORK_CONNECTION_FAILED
    'timeout' => 2002, // IO_NETWORK_CONNECTION_TIMEOUT
    'http' || 'range' => 2004, // IO_BAD_HTTP_STATUS
    'file' => 2005, // IO_FILE_NOT_FOUND
    'decrypt' => 3001, // PARSING_CONTAINER_MALFORMED
    _ => null,
  };

  @override
  String toString() => 'DesktopMediaException($kind)';
}

/// The `error` event payload for a player whose media failed to open, in the
/// shape `NativePlaybackException.fromEvent` reads. Logs only the category.
Map<String, Object> desktopOpenFailure(int playerId, Object error) {
  final failure = error is DesktopMediaException ? error : null;
  AppLog.w(
    'desktop-player',
    'id=$playerId open failed kind=${failure?.kind ?? 'player'} '
        'status=${failure?.httpStatus} '
        'error=${error.runtimeType}: $error',
  );
  return {
    'message': '媒体加载失败，请检查网络或重试',
    'errorCode': ?failure?.errorCode,
    'httpStatusCode': ?failure?.httpStatus,
  };
}

class DesktopMedia {
  DesktopMedia._(this.id, this.url);
  final String id;
  final String url;
  bool _closed = false;

  static Future<DesktopMedia> open(String url, String key) async {
    final libraryPath = desktopMediaLibraryPath();
    // Metadata probing performs synchronous native I/O, away from the UI isolate.
    final result = await Isolate.run(() {
      final lib = _coreLibrary(libraryPath);
      final open = lib.lookupFunction<_OpenNative, _Open>(
        'fq_desktop_media_open',
      );
      final free = lib.lookupFunction<_FreeNative, _Free>(
        'fq_desktop_media_free',
      );
      final request = jsonEncode({'url': url, 'key': key}).toNativeUtf8();
      try {
        final response = open(request);
        if (response == nullptr) throw StateError('无法创建媒体会话');
        try {
          return jsonDecode(response.toDartString()) as Map<String, dynamic>;
        } finally {
          free(response);
        }
      } finally {
        calloc.free(request);
      }
    });
    if (result['error'] case final String error) {
      throw DesktopMediaException(
        error,
        kind: result['kind'] is String ? result['kind'] as String : 'other',
        httpStatus: result['status'] is int ? result['status'] as int : null,
      );
    }
    return DesktopMedia._(result['id'] as String, result['url'] as String);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final lib = _coreLibrary(desktopMediaLibraryPath());
    final close = lib.lookupFunction<_FreeNative, _Free>(
      'fq_desktop_media_close',
    );
    final value = id.toNativeUtf8();
    try {
      close(value);
    } finally {
      calloc.free(value);
    }
  }
}
