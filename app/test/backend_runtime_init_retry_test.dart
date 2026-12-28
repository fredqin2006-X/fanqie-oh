import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/core_library_manager.dart';

/// The bridge runtime is a process-wide one-shot: a successful load is reused,
/// but a load that fails must not be cached, or the app could never start the
/// core again after one bad native init.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(RustBackendTransport.resetRuntimeForTest);

  test(
    'a failed bridge init is not cached and the next attempt runs again',
    () async {
      var attempts = 0;
      RustBackendTransport.runtimeInitializer = () async {
        attempts += 1;
        if (attempts == 1) {
          throw StateError('dlopen failed');
        }
      };

      await expectLater(RustBackendTransport.ensureRuntime(), throwsStateError);
      await RustBackendTransport.ensureRuntime();

      expect(attempts, 2);
    },
  );

  test('a successful bridge init stays cached for the process', () async {
    var attempts = 0;
    RustBackendTransport.runtimeInitializer = () async {
      attempts += 1;
    };

    await RustBackendTransport.ensureRuntime();
    await RustBackendTransport.ensureRuntime();

    expect(attempts, 1);
  });

  test('a half-initialized bridge is reset before the retry', () async {
    // RustLib.init 先写 FRB 的内部状态、再跑 Rust initializers：后一半失败时
    // 直接重试会被 FRB 以 "Should not initialize flutter_rust_bridge twice"
    // 拒绝。这里模拟那条路径，确认重试前先调用了 FRB 的 dispose()。
    var initialized = false;
    var resets = 0;
    var attempts = 0;
    RustBackendTransport.runtimeInitialized = () => initialized;
    RustBackendTransport.disposeRuntime = () {
      resets++;
      initialized = false;
    };
    RustBackendTransport.runtimeInitializer = () async {
      attempts++;
      if (initialized) {
        throw StateError('Should not initialize flutter_rust_bridge twice');
      }
      if (attempts == 1) {
        // 失败时 FRB 的状态已经落下，和真实的半初始化一致。
        initialized = true;
        throw StateError('executeRustInitializers failed');
      }
    };

    await expectLater(RustBackendTransport.ensureRuntime(), throwsStateError);
    expect(initialized, isFalse, reason: '失败后必须把 FRB 的半初始化状态复位');

    await RustBackendTransport.ensureRuntime();
    expect(attempts, 2);
    expect(resets, 1);
  });

  test(
    'an already initialized bridge is reused, never initialized twice',
    () async {
      var attempts = 0;
      var resets = 0;
      RustBackendTransport.runtimeInitialized = () => true;
      RustBackendTransport.disposeRuntime = () => resets++;
      RustBackendTransport.runtimeInitializer = () async => attempts++;

      await RustBackendTransport.ensureRuntime();
      await RustBackendTransport.ensureRuntime();

      expect(attempts, 0);
      expect(resets, 0);
    },
  );

  test(
    'an imported runtime initialization failure retries the bundled core',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'core-runtime-fallback-',
      );
      addTearDown(() async {
        CoreLibraryManager.setInstanceForTest(null);
        if (await support.exists()) await support.delete(recursive: true);
      });
      final backend = Directory('${support.path}/backend');
      await backend.create(recursive: true);
      await File(
        '${backend.path}/imported-core.dll',
      ).writeAsString('candidate');
      await File('${backend.path}/core_library.json').writeAsString(
        jsonEncode({
          'selected': true,
          'attempting': false,
          'importedFile': 'imported-core.dll',
        }),
      );
      final manager = CoreLibraryManager(supportDirectory: () async => support);
      await manager.prepareForStartup();
      CoreLibraryManager.setInstanceForTest(manager);

      var initialized = false;
      var attempts = 0;
      var resets = 0;
      RustBackendTransport.runtimeInitialized = () => initialized;
      RustBackendTransport.disposeRuntime = () {
        initialized = false;
        resets++;
      };
      RustBackendTransport.runtimeInitializer = () async {
        attempts++;
        if (attempts == 1) {
          initialized = true;
          throw StateError('imported core rejected the shell');
        }
        initialized = true;
      };

      await RustBackendTransport.ensureRuntime();

      expect(attempts, 2);
      expect(resets, 1);
      expect(initialized, isTrue);
      expect(manager.currentState.source, CoreLibrarySource.bundled);
      expect(manager.currentState.recoveryNotice, isTrue);
    },
  );
}
