import 'dart:io';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

/// Enabled only for a separate portable distribution. Both application slots
/// share a fresh profile. Never consult the installed app's migration manifest:
/// it can refer to absolute paths outside this distribution and delete files.
class WindowsPortableProfile {
  WindowsPortableProfile._(this.root, this.ready);

  static const enabled = bool.fromEnvironment('FQAPP_WINDOWS_PORTABLE');
  static late final WindowsPortableProfile current;

  final String root;
  final File ready;
  String get profile => p.join(root, 'profile');
  String get hive => p.join(profile, 'support', 'hive');

  static void install() {
    try {
      if (!Platform.isWindows) throw UnsupportedError('Windows only');
      current = open(Platform.environment, Platform.resolvedExecutable);
      current.register();
    } catch (_) {
      // Never fall through to normal app initialization, even if the launcher
      // environment is missing, a directory is locked or migration is required.
      exit(78);
    }
  }

  static WindowsPortableProfile open(
    Map<String, String> env,
    String executable,
  ) {
    final root = env['FQ_PORTABLE_ROOT'] ?? '';
    final slot = env['FQ_PORTABLE_SLOT'] ?? '';
    final ready = env['FQ_PORTABLE_READY'] ?? '';
    if (!p.isAbsolute(root) ||
        (slot != 'A' && slot != 'B') ||
        !p.equals(executable, p.join(root, 'versions', slot, 'fqapp.exe')) ||
        !p.equals(p.dirname(ready), p.join(root, 'state')) ||
        !RegExp(r'^[\da-fA-F-]+\.ready$').hasMatch(p.basename(ready)) ||
        FileSystemEntity.typeSync(ready, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw StateError('请使用便携版根目录的启动器');
    }
    final result = WindowsPortableProfile._(root, File(ready));
    final profile = result.profile;
    for (final key in ['TMP', 'TEMP']) {
      if (!p.equals(env[key] ?? '', p.join(profile, 'temp'))) {
        throw StateError('未隔离临时目录');
      }
    }
    final canonicalRoot = Directory(root).resolveSymbolicLinksSync();
    for (final directory in [
      p.join(root, 'state'),
      profile,
      ...[
        'temp',
        'documents',
        'support',
        'cache',
        'downloads',
      ].map((name) => p.join(profile, name)),
      result.hive,
    ]) {
      final dir = Directory(directory)..createSync();
      if (!p.equals(
        dir.resolveSymbolicLinksSync(),
        p.join(canonicalRoot, p.relative(directory, from: root)),
      )) {
        throw StateError('禁止重定向便携版数据目录');
      }
    }
    final docs = Directory(p.join(profile, 'documents'));
    final boxes = Directory(result.hive);
    final marker = File(p.join(profile, '.portable-format'));
    if (FileSystemEntity.typeSync(marker.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw StateError('禁止重定向便携版数据标记');
    }
    const format = 'fqapp-portable/plain-hive-v1';
    final oldFiles = RegExp(r'\.(hivec?|lock)$', caseSensitive: false);
    final encrypted = RegExp(r'_enc\.(hivec?|lock)$', caseSensitive: false);
    final contents = boxes.listSync(followLinks: false);
    if (docs
            .listSync(followLinks: false)
            .any((e) => oldFiles.hasMatch(e.path)) ||
        contents.any(
          (e) =>
              e is Link ||
              p.basename(e.path) == '.migration-v1.json' ||
              encrypted.hasMatch(e.path),
        ) ||
        (marker.existsSync()
            ? marker.readAsStringSync() != format
            : contents.isNotEmpty)) {
      throw StateError('便携版拒绝未经验证的数据迁移');
    }
    if (!marker.existsSync()) _publish(marker, format);
    return result;
  }

  // The launcher polls for a complete receipt. Do not expose an empty file
  // (or a partially written profile marker after a first-start interruption).
  static void _publish(File destination, String text) {
    final staging = File(
      '${destination.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    staging.createSync(exclusive: true);
    staging.writeAsStringSync(text, flush: true);
    staging.renameSync(destination.path);
  }

  void register() {
    final paths = _PortablePaths(profile);
    PathProviderPlatform.instance = paths;
    // These plugins each construct their own PathProviderWindows rather than
    // using PathProviderPlatform.instance.
    SharedPreferencesStorePlatform.instance = _PortablePrefs(paths);
    SharedPreferencesAsyncPlatform.instance = _PortableAsyncPrefs(paths);
    FlutterSecureStoragePlatform.instance = _PortableSecrets();
  }

  bool _confirmed = false;
  void confirm() {
    if (_confirmed) return;
    _publish(ready, '$pid');
    _confirmed = true;
  }

  // The desktop close handler can absorb storage errors. Publish the request
  // only after its regular shutdown hook has successfully closed Hive.
  Future<Future<void> Function()> prepareRestart(
    String digest,
    Future<void> Function() flush,
  ) async {
    if (!_confirmed || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw StateError('未确认的便携版更新');
    }
    final request = File(p.join(root, 'state', 'request'));
    final temp = File(
      '${request.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temp.create(exclusive: true);
    try {
      await temp.writeAsString('$pid $digest', flush: true);
    } catch (_) {
      await temp.delete();
      rethrow;
    }
    return () async {
      try {
        await flush();
        await temp.rename(request.path);
      } catch (_) {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    };
  }
}

final class _PortablePaths extends PathProviderWindows {
  _PortablePaths(this.root);
  final String root;

  @override
  Future<String> getApplicationDocumentsPath() async =>
      p.join(root, 'documents');
  @override
  Future<String> getApplicationSupportPath() async => p.join(root, 'support');
  @override
  Future<String> getApplicationCachePath() async => p.join(root, 'cache');
  @override
  Future<String> getTemporaryPath() async => p.join(root, 'temp');
  @override
  Future<String> getDownloadsPath() async => p.join(root, 'downloads');
}

final class _PortablePrefs extends SharedPreferencesWindows {
  _PortablePrefs(this._paths);
  final _PortablePaths _paths;

  @override
  PathProviderWindows get pathProvider => _paths;
}

final class _PortableAsyncPrefs extends SharedPreferencesAsyncWindows {
  _PortableAsyncPrefs(this._paths);
  final _PortablePaths _paths;

  @override
  PathProviderWindows get pathProvider => _paths;
}

// The Windows plugin stores DPAPI data under the support path. Its default
// fallback also migrates and deletes credentials in Windows Credential Manager,
// which is shared with existing installations. Disable that fallback entirely.
final class _PortableSecrets extends FlutterSecureStorageWindows {
  static const _local = {'useBackwardCompatibility': 'false'};

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) => super.read(key: key, options: _local);
  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) => super.containsKey(key: key, options: _local);
  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => super.write(key: key, value: value, options: _local);
  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => super.delete(key: key, options: _local);
  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) =>
      super.readAll(options: _local);
  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      super.deleteAll(options: _local);
}
