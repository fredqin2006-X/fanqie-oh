import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/pbkdf2.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

enum AppLockStatus { loading, disabled, enabled, unavailable }

enum AppLockOperationResult {
  success,
  invalidPasscode,
  confirmationMismatch,
  unavailable,
}

/// Stores only a salted verifier in the platform-protected credential store.
/// Ordinary preferences only carry a non-secret enrollment marker so a storage
/// failure cannot lock an install that never enabled app lock.
class AppLockService extends ChangeNotifier {
  AppLockService({
    SecureKeyStorage? storage,
    Future<SharedPreferences> Function()? preferences,
    this.storageTimeout = const Duration(seconds: 5),
    @visibleForTesting this.verifierForTesting,
  }) : _storage = storage ?? _defaultAppLockStorage(),
       _preferences = preferences ?? SharedPreferences.getInstance,
       _status =
           storage == null && Platform.environment.containsKey('FLUTTER_TEST')
           ? AppLockStatus.disabled
           : AppLockStatus.loading;

  static SecureKeyStorage _defaultAppLockStorage() {
    final native = NativeSecureKeyStorage();
    if (native.isSupported) return native;
    return const FlutterSecureKeyStorage();
  }

  static final AppLockService instance = AppLockService();

  static const _credentialKey = 'fqapp_app_lock_credential_v1';
  static const _enabledMarkerKey = 'fqapp_app_lock_enabled_v1';
  static const _formatVersion = 1;
  static const _iterations = 120000;
  static const _saltLength = 16;
  static const _verifierLength = 32;

  final SecureKeyStorage _storage;
  final Future<SharedPreferences> Function() _preferences;
  @visibleForTesting
  final Future<List<int>> Function(String passcode, List<int> salt)?
  verifierForTesting;
  final Duration storageTimeout;
  AppLockStatus _status;
  _AppLockCredential? _credential;
  Future<void>? _loadFuture;
  bool _pendingMarkerCleanup = false;

  AppLockStatus get status => _status;
  bool get isEnabled => _status == AppLockStatus.enabled;
  bool get hasPendingMarkerCleanup => _pendingMarkerCleanup;

  /// Retries clearing a stale `true` enrollment marker after secure storage
  /// confirmed no credential is stored.
  Future<bool> retryPendingMarkerCleanup() async {
    if (!_pendingMarkerCleanup || _status != AppLockStatus.disabled) {
      return !_pendingMarkerCleanup;
    }
    final cleared = await _writeEnabledMarker(false);
    if (cleared) {
      _pendingMarkerCleanup = false;
      notifyListeners();
    }
    return cleared;
  }

  /// Resolves startup state before the application content is mounted.
  /// Storage errors stay unavailable only when app lock may have been enabled.
  Future<void> load({bool retry = false}) {
    final pending = _loadFuture;
    if (pending != null) return pending;
    if (!retry && _status != AppLockStatus.loading) {
      if (_status == AppLockStatus.disabled && _pendingMarkerCleanup) {
        return retryPendingMarkerCleanup().then((_) {});
      }
      return Future<void>.value();
    }
    _status = AppLockStatus.loading;
    notifyListeners();
    final future = _readStoredCredential();
    _loadFuture = future;
    return future.whenComplete(() => _loadFuture = null);
  }

  Future<void> _readStoredCredential() async {
    try {
      await _refreshFromStorage();
    } catch (_) {
      _credential = null;
      _status = AppLockStatus.unavailable;
      notifyListeners();
    }
  }

  Future<void> _refreshFromStorage({
    _AppLockCredential? attempted,
    String? attemptedEncoded,
  }) async {
    final enabledMarker = await _readEnabledMarker();
    final String? stored;
    try {
      stored = await _storage.read(_credentialKey).timeout(storageTimeout);
    } catch (_) {
      _credential = null;
      _status = enabledMarker == false
          ? AppLockStatus.disabled
          : AppLockStatus.unavailable;
      notifyListeners();
      return;
    }
    if (stored == null) {
      _credential = null;
      _status = AppLockStatus.disabled;
      if (enabledMarker == true) {
        final cleared = await _writeEnabledMarker(false);
        _pendingMarkerCleanup = !cleared;
      } else if (enabledMarker == false) {
        _pendingMarkerCleanup = false;
      } else {
        await _writeEnabledMarker(false);
      }
    } else {
      try {
        _credential = attempted != null && attemptedEncoded == stored
            ? attempted
            : _AppLockCredential.decode(stored);
        final markerPersisted =
            enabledMarker == true || await _writeEnabledMarker(true);
        if (markerPersisted) {
          _pendingMarkerCleanup = false;
          _status = AppLockStatus.enabled;
        } else {
          _credential = null;
          _status = AppLockStatus.unavailable;
        }
      } catch (_) {
        _credential = null;
        _status = AppLockStatus.unavailable;
      }
    }
    notifyListeners();
  }

  Future<bool?> _readEnabledMarker() async {
    try {
      final preferences = await _preferences().timeout(storageTimeout);
      return preferences.getBool(_enabledMarkerKey) ?? false;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _writeEnabledMarker(bool enabled) async {
    try {
      final preferences = await _preferences().timeout(storageTimeout);
      return await preferences
          .setBool(_enabledMarkerKey, enabled)
          .timeout(storageTimeout);
    } catch (_) {
      return false;
    }
  }

  /// Creates the lock only after the user has re-entered the same six digits.
  Future<AppLockOperationResult> enable({
    required String passcode,
    required String confirmation,
  }) async {
    if (!isValidPasscode(passcode)) {
      return AppLockOperationResult.invalidPasscode;
    }
    if (passcode != confirmation) {
      return AppLockOperationResult.confirmationMismatch;
    }
    if (_status != AppLockStatus.disabled) {
      return AppLockOperationResult.unavailable;
    }

    final salt = Uint8List.fromList(
      List<int>.generate(_saltLength, (_) => Random.secure().nextInt(256)),
    );
    final credential = _AppLockCredential(
      salt: salt,
      verifier: Uint8List.fromList(await _deriveVerifier(passcode, salt)),
    );
    final encoded = credential.encode();

    try {
      await _storage.write(_credentialKey, encoded).timeout(storageTimeout);
    } catch (_) {
      await _refreshAfterWriteFailure(credential, encoded);
      return AppLockOperationResult.unavailable;
    }
    if (!await _writeEnabledMarker(true)) {
      await _rollbackFailedEnrollment(markerWasWritten: false);
      return AppLockOperationResult.unavailable;
    }

    try {
      final confirmed = await _storage
          .read(_credentialKey)
          .timeout(storageTimeout);
      if (confirmed != encoded) {
        await _rollbackFailedEnrollment(markerWasWritten: true);
        return AppLockOperationResult.unavailable;
      }
      _credential = credential;
      _status = AppLockStatus.enabled;
      _pendingMarkerCleanup = false;
      notifyListeners();
      return AppLockOperationResult.success;
    } catch (_) {
      await _refreshAfterWriteFailure(credential, encoded);
      return AppLockOperationResult.unavailable;
    }
  }

  Future<void> _rollbackFailedEnrollment({
    required bool markerWasWritten,
  }) async {
    try {
      await _storage.delete(_credentialKey).timeout(storageTimeout);
      final remaining = await _storage
          .read(_credentialKey)
          .timeout(storageTimeout);
      if (remaining == null) {
        if (!markerWasWritten) {
          final currentMarker = await _readEnabledMarker();
          if (currentMarker != true) {
            _credential = null;
            _status = AppLockStatus.disabled;
            notifyListeners();
            return;
          }
        }
        final cleared = await _writeEnabledMarker(false);
        if (cleared) {
          _pendingMarkerCleanup = false;
          _credential = null;
          _status = AppLockStatus.disabled;
          notifyListeners();
          return;
        }
        // A stale `true` marker could not be cleared and would lock out the
        // next startup if secure storage fails; do not report a clean rollback.
        _pendingMarkerCleanup = true;
      }
    } catch (_) {
      // The credential may still exist while the non-secret marker failed.
    }
    _credential = null;
    _status = AppLockStatus.unavailable;
    notifyListeners();
  }

  Future<void> _refreshAfterWriteFailure(
    _AppLockCredential attempted,
    String encoded,
  ) => _refreshFromStorage(attempted: attempted, attemptedEncoded: encoded);

  Future<bool> verify(String passcode) async {
    final credential = _credential;
    if (_status != AppLockStatus.enabled ||
        credential == null ||
        !isValidPasscode(passcode)) {
      return false;
    }
    final candidate = await _deriveVerifier(passcode, credential.salt);
    return _constantTimeEquals(candidate, credential.verifier);
  }

  /// Disabling always requires the current passcode and confirms that the
  /// secure-store entry was removed before changing in-memory state.
  Future<AppLockOperationResult> disable(String passcode) async {
    if (_status != AppLockStatus.enabled || _credential == null) {
      return AppLockOperationResult.unavailable;
    }
    if (!await verify(passcode)) return AppLockOperationResult.invalidPasscode;

    final previous = _credential!;
    try {
      await _storage.delete(_credentialKey).timeout(storageTimeout);
      final remaining = await _storage
          .read(_credentialKey)
          .timeout(storageTimeout);
      if (remaining != null) {
        await _refreshAfterWriteFailure(previous, previous.encode());
        return AppLockOperationResult.unavailable;
      }
      final markerCleared = await _writeEnabledMarker(false);
      if (!markerCleared) {
        // Never claim disable succeeded while a stale `true` marker remains:
        // restore the credential if possible so lock state stays consistent,
        // otherwise stay unavailable rather than risking a surprise next-boot lockout.
        try {
          final encoded = previous.encode();
          await _storage.write(_credentialKey, encoded).timeout(storageTimeout);
          final restored = await _storage
              .read(_credentialKey)
              .timeout(storageTimeout);
          if (restored == encoded) {
            _credential = previous;
            _status = AppLockStatus.enabled;
            notifyListeners();
            return AppLockOperationResult.unavailable;
          }
        } catch (_) {}
        _pendingMarkerCleanup = true;
        _credential = null;
        _status = AppLockStatus.unavailable;
        notifyListeners();
        return AppLockOperationResult.unavailable;
      }
      _pendingMarkerCleanup = false;
      _credential = null;
      _status = AppLockStatus.disabled;
      notifyListeners();
      return AppLockOperationResult.success;
    } catch (_) {
      await _refreshAfterWriteFailure(previous, previous.encode());
      return AppLockOperationResult.unavailable;
    }
  }

  static bool isValidPasscode(String value) =>
      RegExp(r'^\d{6}$').hasMatch(value);

  Future<List<int>> _deriveVerifier(String passcode, Uint8List salt) =>
      verifierForTesting?.call(passcode, salt) ??
      compute(_derivePbkdf2Sha256, (
        passcode: passcode,
        salt: salt.toList(),
      ), debugLabel: 'app-lock-credential');

  static bool _constantTimeEquals(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var index = 0; index < left.length; index++) {
      difference |= left[index] ^ right[index];
    }
    return difference == 0;
  }
}

List<int> _derivePbkdf2Sha256(({String passcode, List<int> salt}) input) {
  final derivator = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
    ..init(
      Pbkdf2Parameters(
        Uint8List.fromList(input.salt),
        AppLockService._iterations,
        AppLockService._verifierLength,
      ),
    );
  return derivator.process(Uint8List.fromList(utf8.encode(input.passcode)));
}

class _AppLockCredential {
  const _AppLockCredential({required this.salt, required this.verifier});

  final Uint8List salt;
  final Uint8List verifier;

  String encode() => jsonEncode({
    'version': AppLockService._formatVersion,
    'salt': base64Encode(salt),
    'verifier': base64Encode(verifier),
  });

  factory _AppLockCredential.decode(String encoded) {
    final value = jsonDecode(encoded);
    if (value is! Map<String, dynamic> ||
        value['version'] != AppLockService._formatVersion ||
        value['salt'] is! String ||
        value['verifier'] is! String) {
      throw const FormatException('Invalid app-lock credential');
    }
    final salt = base64Decode(value['salt'] as String);
    final verifier = base64Decode(value['verifier'] as String);
    if (salt.length != AppLockService._saltLength ||
        verifier.length != AppLockService._verifierLength) {
      throw const FormatException('Invalid app-lock credential length');
    }
    return _AppLockCredential(
      salt: Uint8List.fromList(salt),
      verifier: Uint8List.fromList(verifier),
    );
  }
}
