import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';

void main() {
  group('isRetryableTempDirDeleteError', () {
    test(
      'recognizes transient cleanup errors on Linux, macOS, and Windows',
      () {
        expect(
          isRetryableTempDirDeleteError(
            const FileSystemException(
              'Deletion failed',
              '/tmp/x',
              OSError('Directory not empty', 39),
            ),
            isLinux: true,
            isMacOS: false,
            isWindows: false,
          ),
          isTrue,
        );
        expect(
          isRetryableTempDirDeleteError(
            const FileSystemException(
              'Deletion failed',
              '/tmp/x',
              OSError('Directory not empty', 66),
            ),
            isLinux: false,
            isMacOS: true,
            isWindows: false,
          ),
          isTrue,
        );
        expect(
          isRetryableTempDirDeleteError(
            const FileSystemException(
              'Deletion failed',
              r'C:\Temp\x',
              OSError('The directory is not empty.', 145),
            ),
            isLinux: false,
            isMacOS: false,
            isWindows: true,
          ),
          isTrue,
        );
        expect(
          isRetryableTempDirDeleteError(
            const FileSystemException(
              'Deletion failed',
              r'C:\Temp\x',
              OSError('The process cannot access the file', 32),
            ),
            isLinux: false,
            isMacOS: false,
            isWindows: true,
          ),
          isTrue,
        );
        expect(
          isRetryableTempDirDeleteError(
            const FileSystemException(
              'Deletion failed',
              r'C:\Temp\x',
              OSError('Access is denied.', 5),
            ),
            isLinux: false,
            isMacOS: false,
            isWindows: true,
          ),
          isTrue,
        );
        expect(
          isRetryableTempDirDeleteError(
            const PathNotFoundException(
              '/tmp/x/child',
              OSError('No such file', 2),
            ),
            isLinux: true,
            isMacOS: false,
            isWindows: false,
          ),
          isTrue,
        );
      },
    );

    test('does not misclassify non-retryable OS errors across platforms', () {
      expect(
        isRetryableTempDirDeleteError(
          const FileSystemException(
            'Deletion failed',
            '/tmp/x',
            OSError('Operation not permitted', 1),
          ),
          isLinux: true,
          isMacOS: false,
          isWindows: false,
        ),
        isFalse,
      );
      // On Linux, errno 5 is EIO and errno 32 is EPIPE (not Windows lock errors).
      expect(
        isRetryableTempDirDeleteError(
          const FileSystemException(
            'Deletion failed',
            '/tmp/x',
            OSError('Input/output error', 5),
          ),
          isLinux: true,
          isMacOS: false,
          isWindows: false,
        ),
        isFalse,
      );
      expect(
        isRetryableTempDirDeleteError(
          const FileSystemException(
            'Deletion failed',
            '/tmp/x',
            OSError('Broken pipe', 32),
          ),
          isLinux: true,
          isMacOS: false,
          isWindows: false,
        ),
        isFalse,
      );
    });
  });

  group('deleteTempDir', () {
    test('retries transient Directory not empty errors and succeeds', () async {
      final dir = await Directory.systemTemp.createTemp('temp-dir-retry-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      var calls = 0;
      await deleteTempDir(
        dir,
        attempts: 4,
        baseDelay: Duration.zero,
        delete: (target) async {
          calls++;
          if (calls < 3) {
            throw FileSystemException(
              'Deletion failed',
              target.path,
              const OSError('Directory not empty', 39),
            );
          }
          await target.delete(recursive: true);
        },
      );

      expect(calls, 3);
      expect(await dir.exists(), isFalse);
    });

    test('tolerates retryable error after exhausting attempts', () async {
      final dir = await Directory.systemTemp.createTemp('temp-dir-exhaust-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      var calls = 0;
      await deleteTempDir(
        dir,
        attempts: 3,
        baseDelay: Duration.zero,
        delete: (target) async {
          calls++;
          throw FileSystemException(
            'Deletion failed',
            target.path,
            const OSError('Directory not empty', 39),
          );
        },
      );

      expect(calls, 3);
      expect(await dir.exists(), isTrue);
    });

    test('rethrows non-retryable FileSystemException immediately', () async {
      final dir = await Directory.systemTemp.createTemp('temp-dir-fatal-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      var calls = 0;
      await expectLater(
        deleteTempDir(
          dir,
          attempts: 4,
          baseDelay: Duration.zero,
          delete: (target) async {
            calls++;
            throw FileSystemException(
              'Deletion failed',
              target.path,
              const OSError('Operation not permitted', 1),
            );
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(calls, 1);
    });

    test(
      'refuses to delete directories outside Directory.systemTemp',
      () async {
        await expectLater(
          deleteTempDir(Directory.current),
          throwsA(isA<StateError>()),
        );
      },
    );
  });
}
