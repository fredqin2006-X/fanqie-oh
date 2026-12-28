import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:hive_ce/hive.dart';

import 'encrypted_hive.dart';

/// The single entry point every store uses to open a Hive box.
///
/// Upstream v1.0.208 stores its boxes in plaintext and migrates the older
/// encrypted ones. The HarmonyOS build keeps them encrypted with the
/// HUKS-wrapped key: existing `<name>_enc` files open unchanged, and an
/// unavailable key fails the open instead of showing an empty library. Other
/// platforms (the host test runs) follow upstream.
abstract final class AppHive {
  static bool get encrypted => !kIsWeb && Platform.operatingSystem == 'ohos';

  static bool isBoxOpen(HiveInterface hive, String name) =>
      encrypted ? EncryptedHive.isBoxOpen(hive, name) : hive.isBoxOpen(name);

  static Box<E> box<E>(HiveInterface hive, String name) =>
      encrypted ? EncryptedHive.box<E>(hive, name) : hive.box<E>(name);

  static LazyBox<E> lazyBox<E>(HiveInterface hive, String name) =>
      hive.lazyBox<E>(encrypted ? EncryptedHive.encryptedBoxName(name) : name);

  static Future<bool> boxExists(HiveInterface hive, String name) async =>
      (encrypted &&
          await hive.boxExists(EncryptedHive.encryptedBoxName(name))) ||
      await hive.boxExists(name);

  static Future<Box<E>> openBox<E>(
    HiveInterface hive,
    String name, {
    CompactionStrategy? compactionStrategy,
  }) {
    if (encrypted) {
      return EncryptedHive.openBox<E>(
        hive,
        name,
        requireEncryption: true,
        compactionStrategy: compactionStrategy,
      );
    }
    return compactionStrategy == null
        ? hive.openBox<E>(name)
        : hive.openBox<E>(name, compactionStrategy: compactionStrategy);
  }

  static Future<LazyBox<E>> openLazyBox<E>(
    HiveInterface hive,
    String name, {
    CompactionStrategy? compactionStrategy,
  }) {
    if (encrypted) {
      return EncryptedHive.openLazyBox<E>(
        hive,
        name,
        requireEncryption: true,
        compactionStrategy: compactionStrategy,
      );
    }
    return compactionStrategy == null
        ? hive.openLazyBox<E>(name)
        : hive.openLazyBox<E>(name, compactionStrategy: compactionStrategy);
  }
}
