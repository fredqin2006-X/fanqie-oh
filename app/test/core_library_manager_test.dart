import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('core-library-manager-');
  });

  tearDown(() async {
    if (await support.exists()) await support.delete(recursive: true);
  });

  Future<CoreLibraryManager> managerWithState({
    required String importedFile,
    required bool attempting,
  }) async {
    final backend = Directory('${support.path}/backend');
    await backend.create(recursive: true);
    await File('${backend.path}/$importedFile').writeAsString('native core');
    await File('${backend.path}/core_library.json').writeAsString(
      jsonEncode({
        'selected': true,
        'attempting': attempting,
        'importedFile': importedFile,
        'version': 'test-version',
      }),
    );
    return CoreLibraryManager(supportDirectory: () async => support);
  }

  test(
    'FRB and desktop media resolve the same selected library path',
    () async {
      final manager = await managerWithState(
        importedFile: 'imported-core.so',
        attempting: false,
      );

      await manager.prepareForStartup();

      expect(
        manager.activeImportedPath,
        '${support.path}/backend/imported-core.so',
      );
      expect(
        manager.resolveDesktopLibraryPath('/bundled/libfqapi_core.so'),
        manager.activeImportedPath,
      );
      expect(manager.currentState.source, CoreLibrarySource.imported);
    },
  );

  test('a healthy bundled fallback preserves the recovery notice', () async {
    final manager = await managerWithState(
      importedFile: 'crashing-core.dll',
      attempting: true,
    );

    await manager.prepareForStartup();
    await manager.markStartupHealthy();

    expect(manager.activeImportedPath, isNull);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(manager.currentState.recoveryNotice, isTrue);
    expect(await manager.takeRecoveryNotice(), isTrue);
    expect(await manager.takeRecoveryNotice(), isFalse);
  });

  test(
    'invalid candidate leaves the selected imported core untouched',
    () async {
      final manager = await managerWithState(
        importedFile: 'previous-core.dll',
        attempting: false,
      );
      final oldCore = File('${support.path}/backend/previous-core.dll');
      final candidate = File('${support.path}/wrong-format.dll');
      await candidate.writeAsString('not a dynamic library');
      await manager.refreshState();

      await expectLater(
        manager.importCoreFile(XFile(candidate.path)),
        throwsA(isA<CoreLibraryImportException>()),
      );

      expect(manager.currentState.source, CoreLibrarySource.imported);
      expect(manager.currentState.importedFileName, 'previous-core.dll');
      expect(await oldCore.readAsString(), 'native core');
    },
  );

  test(
    'valid host core is copied read-only and staged only after FRB validation',
    () async {
      final candidates = Directory('prebuilt/core')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('windows-x64.dll'))
          .toList();
      expect(candidates, isNotEmpty);
      final manager = CoreLibraryManager(supportDirectory: () async => support);

      final result = await manager.importCoreFile(XFile(candidates.first.path));

      final managed = File('${support.path}/backend/${result.fileName}');
      expect(await managed.exists(), isTrue);
      expect(manager.currentState.source, CoreLibrarySource.imported);
      expect(manager.currentState.pendingRestart, isTrue);
      await expectLater(
        managed.writeAsString('must remain read-only'),
        throwsA(isA<FileSystemException>()),
      );
      await manager.restoreBundledCore();
      expect(manager.currentState.source, CoreLibrarySource.bundled);
      expect(await managed.exists(), isFalse);
    },
    skip: ffi.Abi.current() != ffi.Abi.windowsX64,
  );
}
