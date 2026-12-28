import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/secure_key_provider.dart';

/// The bootstrap awaits this provider during startup, so a secure-storage
/// call that never resolves must degrade (null) instead of hanging startup
/// forever — a wedged Keystore, or an unmocked platform channel in widget
/// tests, both present as a Future that never completes.
void main() {
  test(
    'legacy Hive keys are read-only for valid, missing and malformed entries',
    () async {
      for (final stored in [
        null,
        'malformed',
        base64Encode(List.filled(32, 7)),
      ]) {
        final storage = _FaultStorage();
        if (stored != null) {
          storage.values[SecureKeyProvider.hiveBoxKeyName] = stored;
        }
        final provider = SecureKeyProvider(storage: storage);
        final key = await provider.readHiveKey();
        expect(
          key,
          stored != null && stored != 'malformed' ? List.filled(32, 7) : isNull,
        );
        expect(storage.values[SecureKeyProvider.hiveBoxKeyName], stored);
        expect(storage.writes, 0);
        expect(storage.deleted, isEmpty);
      }
    },
  );

  test(
    'AEADBadTag Hive read preserves the entry and independent device-pool key',
    () async {
      final storage = _FaultStorage();
      storage.values[SecureKeyProvider.hiveBoxKeyName] = 'damaged-entry';
      final provider = SecureKeyProvider(storage: storage);
      final pool = await provider.devicePoolKey();
      final poolEntry = storage.values[SecureKeyProvider.devicePoolKeyName];
      storage.readError = PlatformException(
        code: 'KEYSTORE',
        message: 'AEADBadTagException',
      );
      expect(await provider.readHiveKey(), isNull);
      expect(await provider.devicePoolKey(), same(pool));
      expect(storage.values[SecureKeyProvider.devicePoolKeyName], poolEntry);
      expect(storage.values[SecureKeyProvider.hiveBoxKeyName], 'damaged-entry');
      expect(storage.writes, 1);
      expect(storage.deleted, isEmpty);
    },
  );

  test('Linux never replaces a malformed persisted key', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final storage = InMemorySecureKeyStorage();
    await storage.write(SecureKeyProvider.hiveBoxKeyName, 'malformed');
    expect(await SecureKeyProvider(storage: storage).readHiveKey(), isNull);
    expect(await storage.read(SecureKeyProvider.hiveBoxKeyName), 'malformed');
  });

  test('a never-resolving read degrades to null after the timeout', () async {
    final provider = SecureKeyProvider(
      storage: _HangingStorage(),
      storageTimeout: const Duration(milliseconds: 100),
    );
    final stopwatch = Stopwatch()..start();
    expect(await provider.readHiveKey(), isNull);
    expect(stopwatch.elapsedMilliseconds, lessThan(5000));
  });

  test(
    'a failed load is cached: the next lookup returns null at once',
    () async {
      final provider = SecureKeyProvider(
        storage: _HangingStorage(),
        storageTimeout: const Duration(milliseconds: 100),
      );
      expect(await provider.readHiveKey(), isNull);
      final stopwatch = Stopwatch()..start();
      expect(await provider.readHiveKey(), isNull);
      // Would take another full timeout if the failure were not cached.
      expect(stopwatch.elapsedMilliseconds, lessThan(50));
    },
  );

  test('a throwing store degrades to null', () async {
    AppLog.instance.clear();
    final provider = SecureKeyProvider(
      storage: _ThrowingStorage(),
      storageTimeout: const Duration(milliseconds: 100),
    );
    expect(await provider.readHiveKey(), isNull);
    final entry = AppLog.instance.entries.singleWhere((e) => e.tag == 'keys');
    expect(entry.message, contains('no keystore'));
    expect(entry.message, contains('_ThrowingStorage.read'));
  });

  test(
    'manual retry re-reads a failed key and keeps concurrent loads shared',
    () async {
      final storage = _RecoveringStorage();
      final provider = SecureKeyProvider(storage: storage);
      storage.values[SecureKeyProvider.hiveBoxKeyName] = base64Encode(
        List.filled(32, 7),
      );
      final existing = await SecureKeyProvider(storage: storage).readHiveKey();
      expect(existing, isNotNull);
      storage.fail = true;
      storage.reads = 0;

      expect(await provider.readHiveKey(), isNull);
      expect(storage.reads, 1);
      storage.fail = false;
      expect(await provider.readHiveKey(), isNull);
      expect(storage.reads, 1);

      provider.retryFailedLoads();
      final retry = provider.readHiveKey();
      provider.retryFailedLoads();
      expect(provider.readHiveKey(), same(retry));
      final recovered = await retry;
      expect(recovered, existing);
      expect(storage.reads, 2);
      // Retrying keeps the persisted key and does not replace a cached success.
      expect(storage.writes, 0);
      provider.retryFailedLoads();
      expect(await provider.readHiveKey(), same(recovered));
      expect(storage.reads, 2);
    },
  );

  test('a working store generates once and reuses the persisted key', () async {
    final storage = _MapStorage();
    final first = SecureKeyProvider(
      storage: storage,
      storageTimeout: const Duration(milliseconds: 100),
    );
    final key = await first.devicePoolKey();
    expect(key, isNotNull);
    expect(key!.length, 32);
    expect(await first.devicePoolKey(), same(key));

    // A fresh provider reads the persisted key instead of generating anew.
    final second = SecureKeyProvider(
      storage: storage,
      storageTimeout: const Duration(milliseconds: 100),
    );
    expect(await second.devicePoolKey(), key);
  });
}

class _HangingStorage implements SecureKeyStorage {
  @override
  Future<String?> read(String key) => Completer<String?>().future;

  @override
  Future<void> write(String key, String value) => Completer<void>().future;

  @override
  Future<void> delete(String key) => Completer<void>().future;
}

class _ThrowingStorage implements SecureKeyStorage {
  @override
  Future<String?> read(String key) async => throw StateError('no keystore');

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('no keystore');

  @override
  Future<void> delete(String key) async => throw StateError('no keystore');
}

class _MapStorage implements SecureKeyStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _RecoveringStorage extends _MapStorage {
  bool fail = false;
  int reads = 0;
  int writes = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    if (fail) throw StateError('temporarily unavailable');
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    await super.write(key, value);
  }
}

class _FaultStorage extends _MapStorage {
  Object? readError;
  Object? writeError;
  final deleted = <String>[];
  int writes = 0;

  @override
  Future<String?> read(String key) async {
    if (readError case final error?) throw error;
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    if (writeError case final error?) throw error;
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    deleted.add(key);
    await super.delete(key);
  }
}
