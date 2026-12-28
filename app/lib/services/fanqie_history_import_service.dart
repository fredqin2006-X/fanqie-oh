import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import '../models/fanqie_history.dart';
import 'platform_channel.dart';

class FanqieHistoryImportService {
  static const _account = AppMethodChannel('fqapp/fanqie_account');
  static const _files = AppMethodChannel('fqapp/library_backup');

  Future<FanqieHistoryPreview?> pickFile() async {
    final bytes = await _files.invokeMethod<Uint8List>('openBackup');
    if (bytes == null) return null;
    if (bytes.length < 128 * 1024) return FanqieHistoryPreview.fromBytes(bytes);
    return compute(FanqieHistoryPreview.fromBytes, bytes);
  }

  Future<void> clearSession() => _account.invokeMethod<void>('clearSession');

  Future<void> cancelLogin() async {
    try {
      await _account.invokeMethod<void>('cancelLogin');
    } on PlatformException {
      // Cancellation still aborts Dart/Rust; closing a missing window is best effort.
    } on MissingPluginException {
      // Non-Android hosts have no native login window.
    }
  }
}
