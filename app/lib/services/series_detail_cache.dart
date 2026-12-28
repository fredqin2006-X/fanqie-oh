import 'dart:async';

import '../models/series_detail.dart';
import 'api_client.dart';

/// Coalescing cache for short-drama series detail.
///
/// The feed, the quick-catalog sheet and the player band all ask for series
/// detail one id at a time, and a swipe-heavy session touches a new series
/// every few seconds. Upstream serves those ids in batches
/// (`POST /novel/player/multi_video_detail/v1/`, forwarded by the core as
/// `GET /api/v1/series/batch`), so this cache collects every id asked for
/// inside one short window and spends a single request on the whole group.
///
/// Fidelity note: a batch answer carries `video_data` only — it has no
/// `video_relate_book` (the original-novel card) and no `comment_cnt` (the
/// player's comment entry), so a batch entry is *list grade*. [load] still
/// returns whatever is cached (callers that only render title/cover/episode
/// counts are fine), and it falls back to the single endpoint whenever the
/// batch did not answer an id at all. Surfaces that need the full record (the
/// detail page, the player band) keep calling [ApiClient.seriesDetail] directly.
class SeriesDetailCache {
  SeriesDetailCache({
    Future<Map<String, SeriesDetail>> Function(List<String> ids)? batchFetcher,
    Future<SeriesDetail> Function(String id)? singleFetcher,
    this.ttl = const Duration(minutes: 5),
    this.maxEntries = 200,
    this.batchSize = 5,
    this.coalesceWindow = const Duration(milliseconds: 40),
    this.failureCooldown = const Duration(seconds: 60),
  }) : _batchFetcher =
           batchFetcher ?? ((ids) => ApiClient.instance.seriesDetailBatch(ids)),
       _singleFetcher =
           singleFetcher ?? ((id) => ApiClient.instance.seriesDetail(id));

  /// Process-wide instance used by the UI.
  static final SeriesDetailCache instance = SeriesDetailCache();

  final Future<Map<String, SeriesDetail>> Function(List<String> ids)
  _batchFetcher;
  final Future<SeriesDetail> Function(String id) _singleFetcher;

  /// How long a fetched entry stays usable.
  final Duration ttl;

  /// Upper bound on cached entries (oldest first out).
  final int maxEntries;

  /// Ids per upstream batch call; the official app asks for five.
  final int batchSize;

  /// How long [load] waits before flushing a partial batch. Long enough to
  /// catch the ids a single build pass asks for, short enough to stay invisible.
  final Duration coalesceWindow;

  /// An id whose batch fetch failed is not retried by [warm] for this long.
  ///
  /// [warm] runs from the feed's inline-player sync, which happens on every
  /// feed change; without this a dead upstream would turn one empty screen into
  /// a request per frame. [load] ignores the cooldown — a surface that opens a
  /// sheet still gets its retry.
  final Duration failureCooldown;

  final Map<String, _CacheEntry> _entries = {};
  final Map<String, DateTime> _failedAt = {};
  final Map<String, List<Completer<SeriesDetail>>> _waiters = {};
  final List<String> _pending = [];
  Timer? _flushTimer;
  bool _flushing = false;

  /// Cached detail for [id] when it is still fresh, otherwise `null`.
  SeriesDetail? peek(String id) {
    final entry = _entries[id.trim()];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.storedAt) > ttl) {
      _entries.remove(id.trim());
      return null;
    }
    return entry.detail;
  }

  /// Series detail for [id], sharing the in-flight batch with every other id
  /// asked for in the same window.
  ///
  /// Never throws: a failed batch degrades to the single endpoint and a failed
  /// single call yields [SeriesDetail.empty], matching
  /// [ApiClient.seriesDetail]'s best-effort contract.
  Future<SeriesDetail> load(String id) {
    final key = id.trim();
    if (key.isEmpty) return Future.value(SeriesDetail.empty);
    final cached = peek(key);
    if (cached != null) return Future.value(cached);

    final completer = Completer<SeriesDetail>();
    _waiters.putIfAbsent(key, () => []).add(completer);
    if (!_pending.contains(key)) _pending.add(key);
    _schedule();
    return completer.future;
  }

  /// Batches the given ids so a later [load] answers from cache.
  ///
  /// Used by the feed to prime the next screenful; ids already cached fresh are
  /// skipped.
  Future<void> warm(Iterable<String> ids) async {
    final missing = <String>[];
    final now = DateTime.now();
    for (final raw in ids) {
      final id = raw.trim();
      if (id.isEmpty || missing.contains(id)) continue;
      if (peek(id) != null) continue;
      final failedAt = _failedAt[id];
      if (failedAt != null && now.difference(failedAt) < failureCooldown) {
        continue;
      }
      missing.add(id);
    }
    if (missing.isEmpty) return;
    for (var start = 0; start < missing.length; start += batchSize) {
      final end = (start + batchSize) > missing.length
          ? missing.length
          : start + batchSize;
      await _fetchIntoCache(missing.sublist(start, end));
    }
  }

  void invalidate(String id) => _entries.remove(id.trim());

  void clear() {
    _entries.clear();
    _failedAt.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  /// Cancels pending timers. Tests call this so a pending window does not
  /// outlive the test body.
  void dispose() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pending.clear();
    for (final completers in _waiters.values) {
      for (final completer in completers) {
        if (!completer.isCompleted) completer.complete(SeriesDetail.empty);
      }
    }
    _waiters.clear();
  }

  void _schedule() {
    if (_flushing) return;
    if (_pending.length >= batchSize) {
      unawaited(_flush());
      return;
    }
    _flushTimer ??= Timer(coalesceWindow, () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_flushing) return;
    final ids = List<String>.from(_pending);
    _pending.clear();
    if (ids.isEmpty) return;
    _flushing = true;
    try {
      await _fetchIntoCache(ids);
    } finally {
      _flushing = false;
    }
    // Any id this round could not answer falls back to the single endpoint so
    // the caller still gets a full record rather than nothing.
    for (final id in ids) {
      final completers = _waiters.remove(id);
      if (completers == null) continue;
      final cached = peek(id);
      final detail = cached ?? await _single(id);
      for (final completer in completers) {
        if (!completer.isCompleted) completer.complete(detail);
      }
    }
    if (_pending.isNotEmpty) _schedule();
  }

  Future<void> _fetchIntoCache(List<String> ids) async {
    Map<String, SeriesDetail> batch;
    try {
      batch = await _batchFetcher(ids);
    } on Exception {
      batch = const {};
    }
    final now = DateTime.now();
    for (final id in ids) {
      final detail = batch[id];
      if (detail == null || detail.isEmpty) {
        _failedAt[id] = now;
        continue;
      }
      _put(id, detail);
    }
  }

  Future<SeriesDetail> _single(String id) async {
    try {
      final detail = await _singleFetcher(id);
      if (!detail.isEmpty) _put(id, detail);
      return detail;
    } on Exception {
      return SeriesDetail.empty;
    }
  }

  void _put(String id, SeriesDetail detail) {
    _failedAt.remove(id);
    _entries.remove(id);
    _entries[id] = _CacheEntry(detail, DateTime.now());
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

class _CacheEntry {
  const _CacheEntry(this.detail, this.storedAt);

  final SeriesDetail detail;
  final DateTime storedAt;
}
