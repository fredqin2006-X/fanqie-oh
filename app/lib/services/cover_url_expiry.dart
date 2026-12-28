/// Helpers for signed remote cover URLs (such as Fanqie's `fqnovelpic.com`
/// URLs carrying `x-expires` + `x-signature`).
///
/// Cover URLs persisted in `ShelfStore` expire after 60–90 days and start
/// returning HTTP 403 once evicted from `PosterCache`. Detecting expired or
/// soon-to-expire URLs lets update probes and detail loads refresh them back
/// into the shelf without churning `PosterCache` keys on every check.
library;

/// Refresh signed cover URLs once they enter this window before `x-expires`.
const Duration defaultCoverRefreshWindow = Duration(days: 7);

/// True when [value] is an HTTP(S) cover URL (as opposed to a local file path).
bool isRemoteCoverUrl(String value) {
  final lower = value.trim().toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/// Parses `x-expires` (Unix seconds or milliseconds) from a signed cover URL.
///
/// Returns `null` when [url] is not a remote URL or carries no valid positive
/// `x-expires` query parameter.
DateTime? parseCoverUrlExpiry(String url) {
  final trimmed = url.trim();
  if (!isRemoteCoverUrl(trimmed)) return null;
  final uri = Uri.tryParse(trimmed);
  final raw = uri?.queryParameters['x-expires']?.trim();
  if (raw == null || raw.isEmpty) return null;
  final parsed = int.tryParse(raw);
  if (parsed == null || parsed <= 0) return null;
  final ms = parsed > 100000000000 ? parsed : parsed * 1000;
  return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
}

/// True when [url] carries an `x-expires` parameter that is already expired or
/// will expire within [refreshWindow].
bool isCoverUrlExpiredOrExpiring(
  String url, {
  DateTime? now,
  Duration refreshWindow = defaultCoverRefreshWindow,
}) {
  final expiry = parseCoverUrlExpiry(url);
  if (expiry == null) return false;
  final reference = (now ?? DateTime.now()).toUtc();
  return !expiry.isAfter(reference.add(refreshWindow));
}

/// Decides whether a persisted shelf cover [current] should be replaced with a
/// newly fetched [incoming] cover URL.
///
/// Callers are responsible for honoring user-edited cover protection
/// (`editedFields.contains('cover')`).
///
/// Rules:
/// - Empty [incoming] or identical URLs never trigger a write.
/// - Missing [current] is always filled.
/// - Local file covers (non-HTTP(S)) are never overwritten by a remote URL.
/// - An expired or expiring (`<= refreshWindow`) [current] is replaced unless
///   [incoming] is even older/already expired.
/// - When [allowReplaceValid] is `false`, a non-empty unexpired [current] is
///   preserved (conservative backfill contract).
/// - When [allowReplaceValid] is `true` (fresh metadata from detail or update
///   probes), a valid [current] is replaced if [incoming] points to a different
///   host/path (updated artwork or format) or if [current] has no `x-expires`
///   timestamp; if both point to the exact same host+path and [current] still
///   has more than [refreshWindow] remaining, [current] is kept to avoid
///   churning `PosterCache` keys on every probe.
bool shouldReplaceShelfCover(
  String current,
  String incoming, {
  bool allowReplaceValid = false,
  DateTime? now,
  Duration refreshWindow = defaultCoverRefreshWindow,
}) {
  final trimmedIncoming = incoming.trim();
  if (trimmedIncoming.isEmpty) return false;
  final trimmedCurrent = current.trim();
  if (trimmedCurrent == trimmedIncoming) return false;
  if (trimmedCurrent.isEmpty) return true;
  if (!isRemoteCoverUrl(trimmedCurrent) || !isRemoteCoverUrl(trimmedIncoming)) {
    return false;
  }

  final reference = (now ?? DateTime.now()).toUtc();
  final currentExpiry = parseCoverUrlExpiry(trimmedCurrent);
  final incomingExpiry = parseCoverUrlExpiry(trimmedIncoming);
  final currentExpiring =
      currentExpiry != null &&
      !currentExpiry.isAfter(reference.add(refreshWindow));
  final incomingExpired =
      incomingExpiry != null && !incomingExpiry.isAfter(reference);

  if (incomingExpired) {
    // Never downgrade a valid cover to an already-expired one.
    if (!currentExpiring) return false;
    return incomingExpiry.isAfter(currentExpiry);
  }

  if (currentExpiring) {
    if (incomingExpiry != null && !incomingExpiry.isAfter(currentExpiry)) {
      return false;
    }
    return true;
  }

  if (!allowReplaceValid) return false;

  final currentUri = Uri.tryParse(trimmedCurrent);
  final incomingUri = Uri.tryParse(trimmedIncoming);
  if (currentUri == null || incomingUri == null) return false;
  if (currentUri.host != incomingUri.host ||
      currentUri.path != incomingUri.path) {
    return true;
  }
  return currentExpiry == null;
}
