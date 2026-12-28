import 'dart:io';

import 'package:flutter/foundation.dart';

/// Returns whether [error] is a transient filesystem error that can occur while
/// recursively deleting a test temp directory (e.g. delayed handle release on
/// Windows, concurrent file removal, or transient "Directory not empty").
@visibleForTesting
bool isRetryableTempDirDeleteError(
  FileSystemException error, {
  bool? isWindows,
  bool? isMacOS,
  bool? isLinux,
}) {
  if (error is PathNotFoundException) return true;
  final windows = isWindows ?? Platform.isWindows;
  final macOS = isMacOS ?? Platform.isMacOS;
  final linux = isLinux ?? Platform.isLinux;
  final code = error.osError?.errorCode;
  if (windows) {
    // 2: ERROR_FILE_NOT_FOUND, 3: ERROR_PATH_NOT_FOUND,
    // 5: ERROR_ACCESS_DENIED (delete-pending / delayed handle close),
    // 32: ERROR_SHARING_VIOLATION, 33: ERROR_LOCK_VIOLATION,
    // 145: ERROR_DIR_NOT_EMPTY.
    if (code == 2 ||
        code == 3 ||
        code == 5 ||
        code == 32 ||
        code == 33 ||
        code == 145) {
      return true;
    }
  } else if (macOS) {
    // 2: ENOENT, 16: EBUSY, 17: EEXIST, 66: ENOTEMPTY.
    if (code == 2 || code == 16 || code == 17 || code == 66) {
      return true;
    }
  } else if (linux) {
    // 2: ENOENT, 16: EBUSY, 17: EEXIST, 39: ENOTEMPTY.
    if (code == 2 || code == 16 || code == 17 || code == 39) {
      return true;
    }
  }
  final message = error.osError?.message.toLowerCase() ?? '';
  return message.contains('not empty');
}

/// Deletes a test temp directory, retrying transient filesystem cleanup races.
///
/// File-backed stores (such as Hive) or late filesystem metadata updates may
/// briefly keep a handle open or cause recursive deletion to fail with
/// "Directory not empty" / sharing violations / vanished child paths. Retry a
/// few times with short backoff; if the directory still cannot be removed due
/// to a retryable error, leave it in the system temp root instead of failing
/// the test. Any non-retryable error is rethrown immediately.
Future<void> deleteTempDir(
  Directory directory, {
  int attempts = 6,
  Duration baseDelay = const Duration(milliseconds: 50),
  @visibleForTesting Future<void> Function(Directory directory)? delete,
}) async {
  if (attempts < 1) {
    throw RangeError.value(attempts, 'attempts', 'Must be at least 1');
  }
  if (!await directory.exists()) return;
  final tempRoot = await Directory.systemTemp.resolveSymbolicLinks();
  final String path;
  try {
    path = await directory.resolveSymbolicLinks();
  } on PathNotFoundException {
    return;
  }
  if (!path.startsWith('$tempRoot${Platform.pathSeparator}')) {
    throw StateError('Refusing to delete $path outside the temporary root');
  }
  final remover = delete ?? (dir) => dir.delete(recursive: true);
  for (var attempt = 1; ; attempt++) {
    try {
      await remover(directory);
      return;
    } on FileSystemException catch (error) {
      if (!await directory.exists()) return;
      if (!isRetryableTempDirDeleteError(error)) rethrow;
      if (attempt >= attempts) {
        debugPrint(
          'deleteTempDir: leaving temp directory $path after $attempts '
          'attempts ($error)',
        );
        return;
      }
      await Future<void>.delayed(baseDelay * attempt);
    }
  }
}
