import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import 'app_log.dart';
import 'migrating_secure_key_storage.dart';
import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

export 'secure_key_storage.dart';

/// Owns the independent Rust device-pool key and reads the legacy Hive key.
/// An existing Hive key is never replaced or deleted. HarmonyOS creates one on
/// first run and keeps using it (see `AppHive`); elsewhere it only serves
/// upgrades from old encrypted boxes.
class SecureKeyProvider {
  SecureKeyProvider({
    SecureKeyStorage? storage,
    this.storageTimeout = const Duration(seconds: 10),
  }) : _storage = storage ?? defaultSecureKeyStorage();

  static final SecureKeyProvider instance = SecureKeyProvider();

  /// Hive box encryption key (base64 of 32 random bytes).
  static const hiveBoxKeyName = 'fqapp_hive_encryption_key_v1';

  /// Rust device-pool file encryption key (base64 of 32 random bytes).
  static const devicePoolKeyName = 'fqapp_device_pool_key_v1';

  /// How long a single secure-storage read/write may take before it is
  /// treated as unavailable. The platform channel normally answers in
  /// milliseconds; without a bound, a wedged Keystore — or, in widget tests,
  /// an unmocked channel whose Future never resolves — would hang startup
  /// forever instead of letting callers degrade. Linux deliberately waits for
  /// completion under the process writer lock to avoid late key writes.
  final Duration storageTimeout;

  /// Cooldown after a failed key load: lookups within one startup return the
  /// cached failure instead of each waiting out the full storage timeout.
  /// Manual startup retries clear this cooldown via [retryFailedLoads].
  static const _failureCooldown = Duration(seconds: 30);

  final SecureKeyStorage _storage;
  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _pending = {};
  final Map<String, DateTime> _failedAt = {};

  /// Lets an explicit retry re-read unavailable keys without discarding valid
  /// keys or starting another operation alongside an in-flight load.
  void retryFailedLoads() {
    _failedAt.clear();
  }

  /// Reads the legacy key for the plaintext migration; never creates one.
  Future<Uint8List?> readHiveKey() => _getKey(hiveBoxKeyName);

  /// Hive key for platforms that keep their boxes encrypted (HarmonyOS).
  Future<Uint8List?> getOrCreateKey() {
    _createHiveKey = true;
    return _getKey(hiveBoxKeyName);
  }

  bool _createHiveKey = false;

  Future<Uint8List?> _getKey(String name) {
    final cached = _cache[name];
    if (cached != null) return Future.value(cached);
    final failedAt = _failedAt[name];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _failureCooldown) {
      return Future.value(null);
    }
    return _pending[name] ??= _loadOrCreate(name).then((key) {
      _pending.remove(name);
      return key;
    });
  }

  Future<Uint8List?> _loadOrCreate(String name) async {
    try {
      String? stored;
      final read =
          name == hiveBoxKeyName && _storage is MigratingSecureKeyStorage
          ? _storage.readWithoutImport(name)
          : _storage.read(name);
      // The legacy Hive read is bounded on every platform: it never writes
      // and therefore cannot race a replacement key after timeout.
      stored =
          await (name != hiveBoxKeyName &&
                  defaultTargetPlatform == TargetPlatform.linux
              ? read
              : read.timeout(storageTimeout));
      if (stored != null) {
        try {
          final decoded = base64Decode(stored);
          if (decoded.length == 32) {
            final bytes = Uint8List.fromList(decoded);
            _cache[name] = bytes;
            return bytes;
          }
        } catch (_) {
          // Preserve invalid keys and all data encrypted by them.
        }
      }
      if (stored != null) {
        throw StateError('密钥损坏，拒绝替换现有密钥');
      }
      if (name == hiveBoxKeyName && !_createHiveKey) return null;
      final fresh = Uint8List.fromList(Hive.generateSecureKey());
      final write = _storage.write(name, base64Encode(fresh));
      await (defaultTargetPlatform == TargetPlatform.linux
          ? write
          : write.timeout(storageTimeout));
      if (defaultTargetPlatform == TargetPlatform.linux &&
          await _storage.read(name) != base64Encode(fresh)) {
        throw StateError('Linux 密钥写入确认失败');
      }
      _cache[name] = fresh;
      return fresh;
    } catch (error, stack) {
      // Secure storage unavailable (or wedged past the timeout): record the
      // failure so the rest of this startup degrades immediately instead of
      // each caller waiting out another timeout. Callers decide how to
      // degrade. The generated-but-unpersisted key is deliberately NOT
      // returned: persisting it is what makes it usable next launch.
      _failedAt[name] = DateTime.now();
      AppLog.w('keys', '读取或保存加密密钥失败（$name）', error: error, stack: stack);
      return null;
    }
  }

  /// Device-pool file key for the P1-2 FRB handoff. Same infrastructure as
  /// the Hive key, separate key material.
  Future<Uint8List?> devicePoolKey() => _getKey(devicePoolKeyName);

  @visibleForTesting
  void resetForTest() {
    _cache.clear();
    _pending.clear();
    _failedAt.clear();
  }
}
