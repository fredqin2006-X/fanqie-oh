import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

typedef _InspectNative = Pointer<Utf8> Function(Pointer<Utf8> zipPath);
typedef _InspectDart = Pointer<Utf8> Function(Pointer<Utf8> zipPath);

typedef _LoadNative = Pointer<Utf8> Function(Pointer<Utf8> zipPath);
typedef _LoadDart = Pointer<Utf8> Function(Pointer<Utf8> zipPath);

typedef _UnloadNative = Int32 Function(Pointer<Utf8> pluginId);
typedef _UnloadDart = int Function(Pointer<Utf8> pluginId);

typedef _InvokeNative =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> op,
      Pointer<Utf8> reqJson,
    );
typedef _InvokeDart =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> op,
      Pointer<Utf8> reqJson,
    );

typedef _LogsNative = Pointer<Utf8> Function(Pointer<Utf8> pluginId);
typedef _LogsDart = Pointer<Utf8> Function(Pointer<Utf8> pluginId);

typedef _FreeStringNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeStringDart = void Function(Pointer<Utf8> ptr);

typedef _SetCoreProxyNative = Int32 Function(Pointer<Utf8> baseUrl);
typedef _SetCoreProxyDart = int Function(Pointer<Utf8> baseUrl);

typedef _SetStorageRootNative = Int32 Function(Pointer<Utf8> rootDir);
typedef _SetStorageRootDart = int Function(Pointer<Utf8> rootDir);

typedef _ClearPrivateDataNative =
    Int32 Function(Pointer<Utf8> pluginId, Pointer<Utf8> publisherKey);
typedef _ClearPrivateDataDart =
    int Function(Pointer<Utf8> pluginId, Pointer<Utf8> publisherKey);

typedef _KvSetNative =
    Int32 Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> publisherKey,
      Pointer<Utf8> key,
      Pointer<Utf8> value,
    );
typedef _KvSetDart =
    int Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> publisherKey,
      Pointer<Utf8> key,
      Pointer<Utf8> value,
    );

typedef _KvGetNative =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> publisherKey,
      Pointer<Utf8> key,
    );
typedef _KvGetDart =
    Pointer<Utf8> Function(
      Pointer<Utf8> pluginId,
      Pointer<Utf8> publisherKey,
      Pointer<Utf8> key,
    );

/// Dart FFI binding to the native `wasmi` plugin host (`fq_plugin_host`).
class PluginHostFfi {
  PluginHostFfi._(DynamicLibrary lib)
    : _inspect = lib.lookupFunction<_InspectNative, _InspectDart>(
        'fq_plugin_inspect_zip',
      ),
      _load = lib.lookupFunction<_LoadNative, _LoadDart>('fq_plugin_load'),
      _unload = lib.lookupFunction<_UnloadNative, _UnloadDart>(
        'fq_plugin_unload',
      ),
      _invoke = lib.lookupFunction<_InvokeNative, _InvokeDart>(
        'fq_plugin_invoke',
      ),
      _getLogs = lib.lookupFunction<_LogsNative, _LogsDart>(
        'fq_plugin_get_logs',
      ),
      _freeString = lib.lookupFunction<_FreeStringNative, _FreeStringDart>(
        'fq_plugin_free_string',
      ),
      _setCoreProxy = lib
          .lookupFunction<_SetCoreProxyNative, _SetCoreProxyDart>(
            'fq_plugin_set_core_proxy',
          ),
      _setStorageRoot = _lookupSetStorageRoot(lib),
      _clearPrivateData = _lookupClearPrivateData(lib),
      _kvSet = _lookupKvSet(lib),
      _kvGet = _lookupKvGet(lib);

  static _SetStorageRootDart? _lookupSetStorageRoot(DynamicLibrary lib) {
    try {
      return lib.lookupFunction<_SetStorageRootNative, _SetStorageRootDart>(
        'fq_plugin_set_storage_root',
      );
    } catch (_) {
      return null;
    }
  }

  static _ClearPrivateDataDart? _lookupClearPrivateData(DynamicLibrary lib) {
    try {
      return lib.lookupFunction<_ClearPrivateDataNative, _ClearPrivateDataDart>(
        'fq_plugin_clear_private_data',
      );
    } catch (_) {
      return null;
    }
  }

  static _KvSetDart? _lookupKvSet(DynamicLibrary lib) {
    try {
      return lib.lookupFunction<_KvSetNative, _KvSetDart>('fq_plugin_kv_set');
    } catch (_) {
      return null;
    }
  }

  static _KvGetDart? _lookupKvGet(DynamicLibrary lib) {
    try {
      return lib.lookupFunction<_KvGetNative, _KvGetDart>('fq_plugin_kv_get');
    } catch (_) {
      return null;
    }
  }

  final _InspectDart _inspect;
  final _LoadDart _load;
  final _UnloadDart _unload;
  final _InvokeDart _invoke;
  final _LogsDart _getLogs;
  final _FreeStringDart _freeString;
  final _SetCoreProxyDart _setCoreProxy;
  final _SetStorageRootDart? _setStorageRoot;
  final _ClearPrivateDataDart? _clearPrivateData;
  final _KvSetDart? _kvSet;
  final _KvGetDart? _kvGet;

  static PluginHostFfi? _instance;

  @visibleForTesting
  static List<String> libraryCandidates({
    required String operatingSystem,
    required String resolvedExecutable,
  }) {
    final exeDir = File(resolvedExecutable).parent;
    switch (operatingSystem) {
      case 'macos':
        return [
          '${exeDir.parent.path}/Frameworks/libfq_plugin_host.dylib',
          'libfq_plugin_host.dylib',
        ];
      case 'linux':
        return [
          '${exeDir.path}/lib/libfq_plugin_host.so',
          'libfq_plugin_host.so',
        ];
      case 'windows':
        return ['${exeDir.path}/fq_plugin_host.dll', 'fq_plugin_host.dll'];
      case 'android':
        return const ['libfq_plugin_host.so'];
      default:
        return const [];
    }
  }

  static DynamicLibrary? _openLibrary() {
    if (Platform.isIOS) {
      return DynamicLibrary.process();
    }
    final candidates = libraryCandidates(
      operatingSystem: Platform.operatingSystem,
      resolvedExecutable: Platform.resolvedExecutable,
    );
    for (final path in candidates) {
      try {
        return DynamicLibrary.open(path);
      } catch (_) {
        // Try the next candidate path (e.g. system/RPATH fallback).
      }
    }
    return null;
  }

  static PluginHostFfi? tryOpen() {
    if (_instance != null) return _instance;
    try {
      final lib = _openLibrary();
      if (lib == null) return null;
      _instance = PluginHostFfi._(lib);
      return _instance;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _consumeJson(Pointer<Utf8> ptr) {
    if (ptr == nullptr) {
      return {'ok': false, 'error': 'null native response'};
    }
    try {
      final raw = ptr.toDartString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'ok': false, 'error': 'invalid json response'};
    } finally {
      _freeString(ptr);
    }
  }

  Map<String, dynamic> inspectZip(String zipPath) {
    final p = zipPath.toNativeUtf8();
    try {
      return _consumeJson(_inspect(p));
    } finally {
      malloc.free(p);
    }
  }

  Map<String, dynamic> loadPlugin(String zipPath) {
    final p = zipPath.toNativeUtf8();
    try {
      return _consumeJson(_load(p));
    } finally {
      malloc.free(p);
    }
  }

  void unloadPlugin(String pluginId) {
    final p = pluginId.toNativeUtf8();
    try {
      _unload(p);
    } finally {
      malloc.free(p);
    }
  }

  Map<String, dynamic> invoke(
    String pluginId,
    String op,
    Map<String, dynamic> req,
  ) {
    final pId = pluginId.toNativeUtf8();
    final pOp = op.toNativeUtf8();
    final pReq = jsonEncode(req).toNativeUtf8();
    try {
      return _consumeJson(_invoke(pId, pOp, pReq));
    } finally {
      malloc.free(pId);
      malloc.free(pOp);
      malloc.free(pReq);
    }
  }

  void setCoreProxy(String baseUrl) {
    final pUrl = baseUrl.toNativeUtf8();
    try {
      _setCoreProxy(pUrl);
    } finally {
      malloc.free(pUrl);
    }
  }

  void setStorageRoot(String rootDir) {
    final fn = _setStorageRoot;
    if (fn == null) return;
    final pDir = rootDir.toNativeUtf8();
    try {
      fn(pDir);
    } finally {
      malloc.free(pDir);
    }
  }

  bool clearPrivateData(String pluginId, String publisherKey) {
    final fn = _clearPrivateData;
    if (fn == null) return false;
    final pId = pluginId.toNativeUtf8();
    final pPub = publisherKey.toNativeUtf8();
    try {
      return fn(pId, pPub) == 0;
    } finally {
      malloc.free(pId);
      malloc.free(pPub);
    }
  }

  bool kvSet(String pluginId, String publisherKey, String key, String value) {
    final fn = _kvSet;
    if (fn == null) return false;
    final pId = pluginId.toNativeUtf8();
    final pPub = publisherKey.toNativeUtf8();
    final pKey = key.toNativeUtf8();
    final pVal = value.toNativeUtf8();
    try {
      return fn(pId, pPub, pKey, pVal) == 0;
    } finally {
      malloc.free(pId);
      malloc.free(pPub);
      malloc.free(pKey);
      malloc.free(pVal);
    }
  }

  Map<String, dynamic> kvGet(String pluginId, String publisherKey, String key) {
    final fn = _kvGet;
    if (fn == null) {
      return {'ok': false, 'error': 'kvGet not supported by native host'};
    }
    final pId = pluginId.toNativeUtf8();
    final pPub = publisherKey.toNativeUtf8();
    final pKey = key.toNativeUtf8();
    try {
      return _consumeJson(fn(pId, pPub, pKey));
    } finally {
      malloc.free(pId);
      malloc.free(pPub);
      malloc.free(pKey);
    }
  }

  List<String> getLogs(String pluginId) {
    final pId = pluginId.toNativeUtf8();
    try {
      final res = _consumeJson(_getLogs(pId));
      final logs = res['logs'];
      if (logs is List) {
        return logs.map((e) => e.toString()).toList(growable: false);
      }
      return const [];
    } finally {
      malloc.free(pId);
    }
  }

  /// Runs plugin load (when needed) and invocation on a background worker
  /// isolate so synchronous Rust WASM execution & upstream HTTP never block
  /// Flutter's main UI isolate.
  static Future<Map<String, dynamic>> invokeInIsolate({
    required String zipPath,
    required String pluginId,
    required String op,
    required Map<String, dynamic> req,
    required bool needsLoad,
    String? coreProxyBaseUrl,
  }) => Isolate.run(() {
    final host = PluginHostFfi.tryOpen();
    if (host == null) {
      return const {
        'stage': 'open',
        'ok': false,
        'error': 'WASM 插件宿主库（fq_plugin_host）未加载',
      };
    }
    if (coreProxyBaseUrl != null && coreProxyBaseUrl.isNotEmpty) {
      host.setCoreProxy(coreProxyBaseUrl);
    }
    var loadedNow = false;
    if (needsLoad) {
      final loaded = host.loadPlugin(zipPath);
      if (loaded['ok'] != true) {
        return {
          'stage': 'load',
          'ok': false,
          'error': (loaded['error'] ?? '插件加载失败').toString(),
        };
      }
      loadedNow = true;
    }
    var res = host.invoke(pluginId, op, req);
    if (res['ok'] != true &&
        !loadedNow &&
        (res['error']?.toString().contains('plugin not loaded') ?? false)) {
      final loaded = host.loadPlugin(zipPath);
      if (loaded['ok'] != true) {
        return {
          'stage': 'load',
          'ok': false,
          'error': (loaded['error'] ?? '插件加载失败').toString(),
        };
      }
      loadedNow = true;
      res = host.invoke(pluginId, op, req);
    }
    return {'stage': 'invoke', 'loadedNow': loadedNow, ...res};
  });
}
