import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_platform.dart';
import 'windows_portable_profile.dart';
import 'windows_update_check.dart';

/// The fixed launcher verifies the active slot and signed feed. Only the exact
/// target it accepted during this check can be staged after user confirmation.
class WindowsPortableUpdate {
  WindowsPortableUpdate({this.startHelper = _startHelper});

  static bool get enabled =>
      WindowsPortableProfile.enabled &&
      Platform.isWindows &&
      Platform.environment.containsKey('FQ_PORTABLE_ROOT');

  static String get _root => WindowsPortableProfile.current.root;

  static Future<Process> _startHelper(List<String> arguments) => Process.start(
    p.join(_root, 'fqapp.exe'),
    arguments,
    workingDirectory: _root,
  );

  final Future<Process> Function(List<String>) startHelper;

  File get _rollback => File(p.join(_root, 'state', 'rollback.txt'));

  bool get recovered => enabled && _rollback.existsSync();
  UpdateRecovery get recovery =>
      enabled ? UpdateRecovery.read(_rollback) : UpdateRecovery.unknown;

  Process? _helper;
  WindowsPortableCandidate? _checked;
  bool _busy = false;
  bool _cancelled = false;
  String? _prepared;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _checked = null;
    _helper?.stdin.writeln('cancel');
  }

  Future<void> check(WindowsPortableCandidate candidate) async {
    if (_busy) throw const UpdateFailure('BUSY');
    _prepared = null;
    _checked = null;
    await _run(candidate, null);
    if (_cancelled) throw const UpdateFailure('CANCELLED');
    _checked = candidate;
  }

  Future<void> stage(void Function(double? progress) onProgress) async {
    if (_busy) throw const UpdateFailure('BUSY');
    final candidate = _checked;
    if (candidate == null) throw const UpdateFailure('VERIFY');
    _checked = null;
    await _run(candidate, onProgress);
    if (_cancelled) throw const UpdateFailure('CANCELLED');
    _prepared = candidate.manifestDigest;
  }

  Future<void> _run(
    WindowsPortableCandidate candidate,
    void Function(double?)? progress,
  ) async {
    _busy = true;
    _cancelled = false;
    try {
      final process = await startHelper([
        progress == null ? '--check' : '--stage',
        candidate.channel,
        candidate.source,
        candidate.revision,
        candidate.version,
        candidate.windowsDigest,
        candidate.zipDigest,
        '${candidate.bytes}',
        candidate.manifestDigest,
      ]);
      _helper = process;
      process.stdin.done.ignore();
      final errors = process.stderr.drain<void>();
      if (_cancelled) process.stdin.writeln('cancel');
      var available = false;
      var verifying = false;
      var transferred = 0;
      var staged = false;
      UpdateFailure? failure;
      await for (final line
          in process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())) {
        // An error or STAGED must be terminal. Keep draining stdout, but
        // never let a later line turn a protocol error into a retryable one.
        if (failure != null || staged) {
          failure = const UpdateFailure('VERIFY');
          continue;
        }
        switch (line.split(' ')) {
          case ['AVAILABLE', final length] when !available:
            available = length == '${candidate.bytes}';
            if (!available) failure = const UpdateFailure('VERIFY');
          case ['RESUMED', final start, final length]
              when progress != null &&
                  available &&
                  !verifying &&
                  transferred == 0:
            final offset = _byteCount(start);
            if (offset == null ||
                offset <= 0 ||
                offset >= candidate.bytes ||
                length != '${candidate.bytes}') {
              failure = const UpdateFailure('VERIFY');
            } else {
              transferred = offset;
              progress(offset / candidate.bytes);
            }
          case ['PROGRESS', final done, final length]
              when progress != null && available && !verifying:
            final bytes = _byteCount(done);
            if (bytes != null &&
                bytes >= transferred &&
                bytes <= candidate.bytes &&
                length == '${candidate.bytes}') {
              transferred = bytes;
              progress(bytes / candidate.bytes);
            } else {
              failure = const UpdateFailure('VERIFY');
            }
          case ['VERIFY'] when progress != null && available && !verifying:
            verifying = true;
            progress(null);
          case ['STAGED'] when verifying:
            staged = true;
          case ['ERROR', 'SPACE', final needed, final free]:
            final requiredBytes = _byteCount(needed);
            final availableBytes = _byteCount(free);
            failure =
                requiredBytes != null &&
                    availableBytes != null &&
                    requiredBytes > availableBytes
                ? UpdateFailure._space(requiredBytes, availableBytes)
                : const UpdateFailure('VERIFY');
          case ['ERROR', final reason] when reason != 'CANCELLED':
            failure = UpdateFailure(reason);
          default:
            failure = const UpdateFailure('VERIFY');
        }
      }
      final code = await process.exitCode;
      await errors;
      if (_cancelled || code == 20) throw const UpdateFailure('CANCELLED');
      if (code == 21 && failure != null) throw failure;
      if (failure != null ||
          code != 0 ||
          !available ||
          (progress != null && !staged)) {
        throw const UpdateFailure('VERIFY');
      }
    } finally {
      _helper?.stdin.close().ignore();
      _helper = null;
      _busy = false;
    }
  }

  static final _decimal = RegExp(r'^(0|[1-9][0-9]{0,18})$');
  static int? _byteCount(String value) =>
      _decimal.hasMatch(value) ? int.tryParse(value, radix: 10) : null;

  Future<void> restart() async {
    final digest = _prepared;
    final desktop = DesktopPlatform.instance;
    final flush = desktop.beforeClose;
    if (digest == null || _cancelled || flush == null) {
      throw const UpdateFailure('VERIFY');
    }
    _prepared = null;
    desktop.beforeClose = await WindowsPortableProfile.current.prepareRestart(
      digest,
      flush,
    );
    desktop.onWindowClose();
  }
}

enum UpdateRecovery {
  failed('ROLLBACK_FAILED', '上次启动失败，已恢复到可用版本。'),
  blocked('ROLLBACK_BLOCKED', '上次更新未能切换版本，已恢复到可用版本。'),
  interrupted('ROLLBACK_INTERRUPTED', '上次更新中断，已恢复到可用版本。'),
  unknown('ROLLBACK', '上次更新未完成，已恢复到可用版本。');

  const UpdateRecovery(this.code, this.message);
  final String code;
  final String message;

  // The marker is local and mutable. Never include its text or a file error.
  static UpdateRecovery read(File marker) {
    try {
      if (FileSystemEntity.typeSync(marker.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return unknown;
      }
      final input = marker.openSync();
      try {
        return switch (ascii.decode(input.readSync(12))) {
          'failed' => failed,
          'blocked' => blocked,
          'interrupted' => interrupted,
          _ => unknown,
        };
      } finally {
        input.closeSync();
      }
    } on Exception {
      return unknown;
    }
  }
}

class UpdateFailure implements Exception {
  const UpdateFailure(this._code) : requiredBytes = null, availableBytes = null;
  const UpdateFailure._space(this.requiredBytes, this.availableBytes)
    : _code = 'SPACE';

  final String _code;
  final int? requiredBytes;
  final int? availableBytes;

  // Only local, fixed strings can appear in the dialog and clipboard.
  static const _messages = {
    'NETWORK': '无法获取更新文件，请检查网络后重试。',
    'ACCESS': '没有写入权限，请将便携版放在可写目录。',
    'BUSY': '另一次更新正在进行，请稍后重试。',
    'LOCKED': '更新文件正被占用，请关闭占用它的程序后重试。',
    'SPACE': '磁盘空间不足，请释放空间后重试。',
    'SPACE_CHECK': '无法检查便携版所在磁盘的可用空间，请确认磁盘可用后重试。',
    'SIGNATURE': '更新签名校验未通过，已停止更新。请查看官方发布页。',
    'INCOMPATIBLE': '此版本尚未获准自动升级到目标版本，请保留当前版本并查看发布说明。',
    'CHANGED': '发布内容已变化，请重新检查更新。',
    'CORRUPT': '更新包不完整或已损坏，请重新下载。',
    'VERIFY': '签名、文件或兼容性校验未通过，已停止更新。',
    'CANCELLED': '已取消更新，当前版本可继续使用。',
    'IO': '无法读写更新文件，请检查便携版目录和文件是否完整。',
  };

  String get code => _messages.containsKey(_code) ? _code : 'VERIFY';
  bool get manual =>
      const {'VERIFY', 'SIGNATURE', 'INCOMPATIBLE'}.contains(code);

  String get message {
    if (requiredBytes case final needed?) {
      final requiredMiB = (needed - 1) ~/ 1048576 + 1;
      final availableMiB = availableBytes! ~/ 1048576;
      return '磁盘空间不足，预计更新需要 $requiredMiB MiB，当前可用 $availableMiB MiB。请释放空间后重试。';
    }
    return _messages[code]!;
  }
}
