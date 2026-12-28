import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'vps_fallback_preferences.dart';

/// Shared HMAC-SHA256 request & `/src/*` capability signer for the VPS
/// fallback backend.
///
/// The canonical string and signed resource prefix MUST match the Rust VPS
/// server byte-for-byte.
class VpsHmacSigner {
  VpsHmacSigner._();

  static const String timestampHeader = 'X-FQ-Timestamp';
  static const String nonceHeader = 'X-FQ-Nonce';
  static const String signatureHeader = 'X-FQ-Signature';
  static const String instanceHeader = 'X-FQ-Instance';
  static const String serverTimeHeader = 'X-FQ-Server-Time';

  static final Random _secureRandom = Random.secure();

  /// Lowercase hex SHA-256 digest of [bytes].
  static String sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

  /// Generates 16 cryptographically random bytes encoded as 32 lowercase hex
  /// characters (satisfies `8..=64` ASCII `[A-Za-z0-9_-]`).
  static String generateNonce() {
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(
        _secureRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
      );
    }
    return buffer.toString();
  }

  /// Strips the local-only `_playback_purpose` query parameter without
  /// decoding or re-encoding any remaining path or query segments.
  static Uri stripLocalParams(Uri uri) {
    if (!uri.hasQuery) return uri;
    final raw = uri.toString();
    final hashIndex = raw.indexOf('#');
    final fragment = hashIndex >= 0 ? raw.substring(hashIndex) : '';
    final withoutFragment = hashIndex >= 0 ? raw.substring(0, hashIndex) : raw;
    final queryIndex = withoutFragment.indexOf('?');
    if (queryIndex < 0) return uri;

    final prefix = withoutFragment.substring(0, queryIndex);
    final rawQuery = withoutFragment.substring(queryIndex + 1);
    if (rawQuery.isEmpty) {
      return Uri.parse('$prefix$fragment');
    }

    final kept = <String>[];
    var removed = false;
    for (final segment in rawQuery.split('&')) {
      final eqIndex = segment.indexOf('=');
      final key = eqIndex >= 0 ? segment.substring(0, eqIndex) : segment;
      if (key == '_playback_purpose') {
        removed = true;
        continue;
      }
      kept.add(segment);
    }
    if (!removed) return uri;
    final rebuiltQuery = kept.join('&');
    if (rebuiltQuery.isEmpty) {
      return Uri.parse('$prefix$fragment');
    }
    return Uri.parse('$prefix?$rebuiltQuery$fragment');
  }

  /// Builds the exact newline-joined canonical string signed by HMAC-SHA256:
  /// `METHOD\nPATH\nQUERY\nTIMESTAMP\nNONCE\nBODY_SHA256\nINSTANCE`, where
  /// [instance] is the per-install instance ID also sent as [instanceHeader].
  static String buildCanonicalString({
    required String method,
    required String rawPath,
    required String rawQuery,
    required int timestampSec,
    required String nonce,
    required Uint8List body,
    required String instance,
  }) {
    final upperMethod = method.trim().toUpperCase();
    final normalizedPath = rawPath.isEmpty
        ? '/'
        : (rawPath.startsWith('/') ? rawPath : '/$rawPath');
    final cleanQuery = rawQuery.startsWith('?')
        ? rawQuery.substring(1)
        : rawQuery;
    final bodyHash = sha256Hex(body);
    return '$upperMethod\n$normalizedPath\n$cleanQuery\n$timestampSec\n'
        '$nonce\n$bodyHash\n$instance';
  }

  /// Computes lowercase hex HMAC-SHA256 of [message] using UTF-8 [secret].
  static String hmacSha256Hex(String secret, String message) {
    final hmac = Hmac(sha256, utf8.encode(secret));
    return hmac.convert(utf8.encode(message)).toString();
  }

  /// Produces the HMAC authentication headers for one wire request,
  /// including the per-install [instance] ID bound into the signature.
  static Map<String, String> signHeaders({
    required String method,
    required String rawPath,
    required String rawQuery,
    required Uint8List body,
    required String secret,
    required String instance,
    int? timestampSec,
    String? nonce,
  }) {
    final ts = timestampSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final actualNonce = nonce ?? generateNonce();
    final canonical = buildCanonicalString(
      method: method,
      rawPath: rawPath,
      rawQuery: rawQuery,
      timestampSec: ts,
      nonce: actualNonce,
      body: body,
      instance: instance,
    );
    final signature = hmacSha256Hex(secret, canonical);
    return {
      timestampHeader: '$ts',
      nonceHeader: actualNonce,
      signatureHeader: signature,
      instanceHeader: instance,
    };
  }

  /// Produces the signed `/src/*` capability base URL ending with `/`:
  /// `{serverUrl}/_signed/{exp}/{instance}/{sig}/`, where `sig` is
  /// HMAC-SHA256 over `SRC-CAP\n{exp}\n{instance}` so media capability URLs
  /// are bound to the same per-install instance as signed API requests.
  ///
  /// Expiry is quantized to 15-minute buckets (`((nowSec ~/ 900) * 900) + 1800`)
  /// so image/video cache keys stay stable for 15–30 minutes while remaining
  /// within the server's `<= now + 3600` window.
  static String signedResourceBase(
    String serverUrl,
    String secret, {
    required String instance,
    DateTime? now,
  }) {
    final nowSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    final exp = ((nowSec ~/ 900) * 900) + 1800;
    final sig = hmacSha256Hex(secret, 'SRC-CAP\n$exp\n$instance');
    final normalized = VpsFallbackConfig.normalizeUrl(serverUrl);
    return '$normalized/_signed/$exp/$instance/$sig/';
  }
}
