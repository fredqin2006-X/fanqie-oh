import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../models/backup_extras.dart';
import '../../models/library_backup.dart';
import '../../models/reader_marks_backup.dart';
import '../../models/shelf_identity.dart';
import '../../models/webdav_sync_document.dart';
import '../reader_bookmark_store.dart';
import '../reader_underline_store.dart';
import '../shelf_store.dart';
import '../webdav_client.dart';
import 'sync_document.dart';
import 'sync_snapshot.dart';
import 'sync_transport.dart';

/// The public file keeps the upstream wire format. The private file is a
/// conditional-write journal for the version information upstream cannot keep.
class UpstreamWebDavExchange {
  UpstreamWebDavExchange(this.publicFile, this.journal);

  factory UpstreamWebDavExchange.connect(WebDavConfig config) =>
      UpstreamWebDavExchange(
        WebDavClient(config),
        WebDavClient(config, forSyncMetadata: true),
      );

  final WebDavClient publicFile;
  final WebDavClient journal;
  static const _externalActor = '00000000000000000000000000000000';

  Future<({SyncDocument document, LibraryBackup? remote, String revision})>
  preview(SyncDocument local, {bool requireJournal = false}) async {
    final state = await _read(requireJournal: requireJournal);
    return (
      document: await _mergeForPreview(state, local),
      remote: state.publicDocument?.backup,
      revision: syncJson([state.publicFile.etag, state.journal.etag]),
    );
  }

  Future<SyncDocument> sync(
    SyncDocument local, {
    bool requireJournal = false,
    SyncSnapshot? localPriority,
  }) async {
    for (var attempt = 0; attempt < 8; attempt++) {
      final state = await _read(requireJournal: requireJournal);
      final pending = state.pending;
      if (pending != null) {
        final hash = _hash(state.publicFile.bytes);
        var journalEtag = state.journal.etag;
        if (hash != pending.targetHash) {
          if (hash != pending.baseHash) _interrupted();
          // Change the journal ETag before helping finish another writer's
          // proposal. The original writer can no longer cancel it on a 412.
          final adopted = _Proposal(
            pending.baseHash,
            pending.upgradedBytes ?? pending.publicBytes,
            pending.document,
          );
          final reservation = _encode(state.committed, adopted);
          if (!await journal.write(reservation, journalEtag)) continue;
          final saved = await journal.read();
          if (_hash(saved.bytes) != _hash(reservation)) continue;
          journalEtag = saved.etag;
          final written = await publicFile.write(
            adopted.publicBytes,
            state.publicFile.etag,
          );
          if (!written) continue;
        }
        if (!await journal.write(
          _encode(pending.document, null),
          journalEtag,
        )) {
          continue;
        }
        // A pending proposal may have come from a different device. The next
        // iteration incorporates our local changes against its committed state.
        continue;
      }

      final plan = await _prepareWrite(state, local, localPriority);
      final proposal = plan.proposal;
      if (proposal == null) {
        final committed = plan.committed;
        if (committed != null &&
            !await journal.write(committed, state.journal.etag)) {
          continue;
        }
        return plan.document;
      }

      if (!await journal.write(proposal.reservation, state.journal.etag)) {
        continue;
      }
      final saved = await journal.read();
      if (await _hashInBackground(saved.bytes) != proposal.reservationHash) {
        continue;
      }
      if (!await publicFile.write(proposal.projection, state.publicFile.etag)) {
        final observed = await publicFile.read();
        if (await _hashInBackground(observed.bytes) == proposal.targetHash) {
          continue;
        }
        // A definite precondition failure leaves the old public revision
        // untouched by this writer. Remove only our exact journal proposal.
        await journal.write(_encode(state.committed, null), saved.etag);
        continue;
      }
      if (await journal.write(plan.committed!, saved.etag)) {
        return plan.document;
      }
    }
    throw const SyncFailure('WebDAV 文件同时被修改，请重试同步');
  }

  static Never _interrupted() =>
      throw const SyncFailure('上游文件在上次同步中途被修改，已保留云端文件和本机进度，请检查该目录的备份。');

  static Future<SyncDocument> _mergeForPreview(
    _RemoteState state,
    SyncDocument local,
  ) => Isolate.run(() => _merge(state, local));

  static Future<
    ({
      SyncDocument document,
      Uint8List? committed,
      ({
        Uint8List projection,
        Uint8List reservation,
        String? reservationHash,
        String targetHash,
      })?
      proposal,
    })
  >
  _prepareWrite(
    _RemoteState state,
    SyncDocument local,
    SyncSnapshot? localPriority,
  ) => Isolate.run(() {
    final merged = _merge(state, local);
    if (localPriority != null) {
      // Resolve conflicts inside each conditional write. The journal owns
      // this counter, so concurrent device edits keep their own version IDs.
      applyLocalPriority(
        merged,
        localPriority,
        actor: _externalActor,
        wall: DateTime.now().millisecondsSinceEpoch,
      );
    }
    final projection = _project(merged, state.publicDocument);
    WebDavSyncDocument.decode(projection);
    final current = state.publicFile.bytes;
    if (_sameProjection(projection, current)) {
      final unchanged =
          syncJson(merged.toJson()) == syncJson(state.committed?.toJson());
      return (
        document: merged,
        committed: unchanged ? null : _encode(merged, null),
        proposal: null,
      );
    }
    final proposal = _Proposal(_hash(current), projection, merged);
    final reservation = _encode(state.committed, proposal);
    return (
      document: merged,
      committed: _encode(merged, null),
      proposal: (
        projection: projection,
        reservation: reservation,
        reservationHash: _hash(reservation),
        targetHash: proposal.targetHash,
      ),
    );
  });

  Future<_RemoteState> _read({required bool requireJournal}) async {
    final metadata = await journal.read();
    if (requireJournal && metadata.bytes == null) {
      throw const SyncFailure('云端 WebDAV 合并日志已消失，已停止自动重建');
    }
    final file = await publicFile.read();
    return _decodeInBackground(file, metadata);
  }

  static Future<_RemoteState> _decodeInBackground(
    WebDavRemote file,
    WebDavRemote metadata,
  ) => Isolate.run(() {
    final document = file.bytes == null
        ? null
        : WebDavSyncDocument.decode(file.bytes!);
    SyncDocument? committed;
    _Proposal? pending;
    if (metadata.bytes case final bytes?) {
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! Map<String, dynamic> ||
          raw['format'] != 'fqapp.webdav-state' ||
          raw['version'] != 1) {
        throw const FormatException('WebDAV 合并日志格式不受支持');
      }
      if (raw['committed'] case final Map<String, dynamic> saved) {
        committed = SyncDocument.fromJson(saved);
      } else if (raw['committed'] != null) {
        throw const FormatException('WebDAV 合并日志损坏');
      }
      if (raw['pending'] case final Map<String, dynamic> candidate) {
        pending = _Proposal.fromJson(candidate);
      } else if (raw['pending'] != null) {
        throw const FormatException('WebDAV 待提交记录损坏');
      }
    }
    return _RemoteState(file, metadata, document, committed, pending);
  });

  // _project takes the daily maximum with the previous public file. A
  // journal can therefore select 30s while its own projection contains 60s.
  // Accept only maxima reproducible from the same live concurrent records.
  static bool _isProjectedStat(
    SyncDocument document,
    String key,
    Map<String, dynamic>? selected,
    Map<String, dynamic>? projected,
  ) {
    if (!key.startsWith('rt|') || selected == null || projected == null) {
      return false;
    }
    final versions = document.records[key];
    if (versions == null || versions.length < 2) return false;
    final days = <String, double>{};
    for (final version in versions) {
      final raw = version.value?['days'];
      if (raw is! Map) return false;
      for (final entry in raw.entries) {
        final seconds = entry.value;
        if (entry.key is! String ||
            seconds is! num ||
            !seconds.isFinite ||
            seconds < 0) {
          return false;
        }
        final day = entry.key as String;
        if (seconds > (days[day] ?? 0)) days[day] = seconds.toDouble();
      }
    }
    return syncJson({...selected, 'days': days}) == syncJson(projected);
  }

  static SyncDocument _merge(_RemoteState state, SyncDocument local) {
    var base = state.committed;
    if (state.pending case final pending?) {
      final hash = _hash(state.publicFile.bytes);
      if (hash != pending.baseHash && hash != pending.targetHash) {
        _interrupted();
      }
      if (hash == pending.targetHash) base = pending.document;
    }
    final remote = state.publicDocument;
    if (remote == null && base != null) {
      throw const SyncFailure('云端 fqapp-sync.json 已消失，已停止自动重建');
    }
    final upstream = base?.copy() ?? SyncDocument();
    if (remote != null) {
      final before = base?.visible ?? const <String, Map<String, dynamic>>{};
      final incoming = SyncSnapshot.fromBackup(remote.backup).values;
      final removed = <String, int>{};
      for (final row in remote.removedShelf.entries) {
        final key = ShelfIdentity.parseContentKey(
          row.key.substring(ShelfIdentity.storagePrefix.length),
        );
        if (key == null || key.source != ShelfIdentity.fanqie) continue;
        final id = 's|${key.kind}|${key.contentId}';
        if ((incoming[id]?['addedAt'] as int? ?? -1) <= row.value) {
          incoming.remove(id);
          removed[id] = row.value;
        }
      }
      final remoteHasGroups = remote.backup.groups.isNotEmpty;
      final remoteHasMarks =
          remote.backup.readingMarks != null &&
          !remote.backup.readingMarks!.isEmpty;
      final remoteHasStats =
          remote.backup.readingStats != null &&
          !remote.backup.readingStats!.isEmpty;
      final remoteHasReplacements =
          remote.backup.textReplacements != null &&
          !remote.backup.textReplacements!.isEmpty;
      final remoteHasThemes =
          remote.backup.themes != null && !remote.backup.themes!.isEmpty;
      final remoteHasSettings =
          remote.backup.settings != null && !remote.backup.settings!.isEmpty;
      bool omittedDomain(String key) {
        if ((key.startsWith('gp|') || key.startsWith('ga|')) &&
            !remoteHasGroups) {
          return true;
        }
        if ((key.startsWith('bm|') ||
                key.startsWith('up|') ||
                key.startsWith('ur|')) &&
            !remoteHasMarks) {
          return true;
        }
        if (key.startsWith('rt|') && !remoteHasStats) return true;
        if ((key.startsWith('tr|') || key.startsWith('trm|')) &&
            !remoteHasReplacements) {
          return true;
        }
        if ((key.startsWith('th|') || key.startsWith('thp|')) &&
            !remoteHasThemes) {
          return true;
        }
        if (key.startsWith('st|') && !remoteHasSettings) return true;
        return false;
      }

      var staleProgress = false;
      var otherChanges = false;
      for (final key in {...before.keys, ...incoming.keys, ...removed.keys}) {
        final value = incoming[key];
        if (value == null && omittedDomain(key)) {
          // Older builds' fqapp-sync.json omits expanded domains; never treat
          // absence of an unsupported domain as causal deletion of local data.
          continue;
        }
        if (value == null && before[key] == null) {
          if (!removed.containsKey(key) || upstream.records.containsKey(key)) {
            continue;
          }
        } else if (syncJson(value) == syncJson(before[key])) {
          continue;
        }
        // A restored public file has no causal metadata. Promoting a stale
        // read to an external edit would make it supersede the journal.
        final readTime = bookProgressTime(key, value);
        if (readTime != null &&
            readTime < (bookProgressTime(key, before[key]) ?? 0)) {
          staleProgress = true;
          continue;
        }
        if (!_isProjectedStat(upstream, key, before[key], value)) {
          otherChanges = true;
        }
        upstream.change(
          key,
          value,
          actor: _externalActor,
          wall:
              removed[key] ??
              (value?['time'] ?? value?['addedAt'] ?? value?['at']) as int? ??
              remote.backup.createdAt.millisecondsSinceEpoch,
        );
      }
      // Only repair a pure progress regression automatically. Replaying the
      // rest of an old snapshot could delete new rows or resurrect old ones.
      if (staleProgress && otherChanges) {
        throw const SyncFailure(
          '云端阅读进度较旧，其他记录也有变化，已停止本次写入。请检查 WebDAV 同步文件与合并日志是否来自同一份备份。',
        );
      }
    }
    // A not-yet-projected proposal still carries device edits. Include them
    // during a read-only preview, without treating them as upstream edits.
    if (state.pending case final pending?) upstream.merge(pending.document);
    upstream.merge(local);
    SyncSnapshot.fromDocument(upstream);
    return upstream;
  }

  static Uint8List _project(SyncDocument merged, WebDavSyncDocument? previous) {
    final desired = SyncSnapshot.fromDocument(merged).toBackup();
    final old = previous?.backup;
    final removed = {...?previous?.removedShelf};
    for (final entry in merged.records.entries) {
      if (!entry.key.startsWith('s|') ||
          !entry.value.any((version) => version.value == null)) {
        continue;
      }
      final parts = entry.key.split('|');
      final key = ShelfIdentity.storageKeyFor(parts[1], parts[2]);
      for (final version in entry.value.where((v) => v.value == null)) {
        if (version.wall > (removed[key] ?? -1)) removed[key] = version.wall;
      }
    }

    final shelf =
        [
          ...desired.shelf,
          for (final record in old?.shelf ?? const <ShelfRecord>[])
            if (record.item.source != ShelfIdentity.fanqie) record,
        ]..sort(
          (a, b) =>
              ShelfStore.keyOf(a.item).compareTo(ShelfStore.keyOf(b.item)),
        );
    for (final record in desired.shelf) {
      final key = ShelfStore.keyOf(record.item);
      // A re-add that observed the deletion wins even with a skewed clock.
      if (record.addedAt.millisecondsSinceEpoch <= (removed[key] ?? -1)) {
        removed.remove(key);
      }
    }
    final history =
        [
          ...desired.history,
          for (final record in old?.history ?? const <Map<String, dynamic>>[])
            if (record['source'] != null &&
                record['source'] != ShelfIdentity.fanqie)
              record,
        ]..sort(
          (a, b) => LibraryBackup.historyIdentity(
            a,
          ).compareTo(LibraryBackup.historyIdentity(b)),
        );
    final watchedIds = desired.watched.keys.toList()..sort();
    // Preserve local-book marks from previous public file alongside synced portable marks.
    final projectedMarks = _mergeProjectedMarks(
      desired.readingMarks,
      old?.readingMarks,
    );
    final projectedStats = ReadingStatsBackup.merge(
      desired.readingStats,
      old?.readingStats,
    );
    final backup = LibraryBackup.capture(
      shelf: shelf,
      history: history,
      watched: {for (final id in watchedIds) id: desired.watched[id]!},
      createdAt: old?.createdAt,
      aiData: old?.aiData,
      groups: desired.groups.isNotEmpty
          ? desired.groups
          : (old?.groups ?? const {}),
      readingMarks: projectedMarks,
      readingStats: projectedStats.isEmpty ? null : projectedStats,
      textReplacements: desired.textReplacements ?? old?.textReplacements,
      themes: desired.themes ?? old?.themes,
      settings: desired.settings ?? old?.settings,
    );
    return WebDavSyncDocument(backup, removed).encode();
  }

  static ReaderMarksBackup? _mergeProjectedMarks(
    ReaderMarksBackup? desired,
    ReaderMarksBackup? old,
  ) {
    if (desired == null && old == null) return null;
    final bookmarks = <ReaderBookmark>[
      ...?desired?.bookmarks,
      for (final b in old?.bookmarks ?? const <ReaderBookmark>[])
        if (b.bookId.startsWith('local_')) b,
    ];
    final paragraphs = <ReaderUnderline>[
      ...?desired?.paragraphs,
      for (final p in old?.paragraphs ?? const <ReaderUnderline>[])
        if (p.bookId.startsWith('local_')) p,
    ];
    final selections = <ReaderRangeUnderline>[
      ...?desired?.selections,
      for (final s in old?.selections ?? const <ReaderRangeUnderline>[])
        if (s.bookId.startsWith('local_')) s,
    ];
    final merged = ReaderMarksBackup(
      bookmarks: bookmarks,
      paragraphs: paragraphs,
      selections: selections,
      localBooks: old?.localBooks ?? const {},
    );
    return merged.isEmpty ? null : merged;
  }

  static bool _sameProjection(Uint8List candidate, Uint8List? current) =>
      current != null &&
      syncJson(jsonDecode(utf8.decode(candidate))) ==
          syncJson(
            jsonDecode(
              utf8.decode(WebDavSyncDocument.decode(current).encode()),
            ),
          );

  static String? _hash(Uint8List? bytes) =>
      bytes == null ? null : sha256.convert(bytes).toString();

  static Future<String?> _hashInBackground(Uint8List? bytes) =>
      Isolate.run(() => _hash(bytes));

  static Uint8List _encode(SyncDocument? committed, _Proposal? pending) =>
      Uint8List.fromList(
        utf8.encode(
          syncJson({
            'format': 'fqapp.webdav-state',
            'version': 1,
            'committed': committed?.toJson(),
            if (pending != null) 'pending': pending.toJson(),
          }),
        ),
      );

  void close() {
    publicFile.close();
    journal.close();
  }
}

class _RemoteState {
  const _RemoteState(
    this.publicFile,
    this.journal,
    this.publicDocument,
    this.committed,
    this.pending,
  );

  final WebDavRemote publicFile, journal;
  final WebDavSyncDocument? publicDocument;
  final SyncDocument? committed;
  final _Proposal? pending;
}

class _Proposal {
  _Proposal(
    this.baseHash,
    this.publicBytes,
    this.document, {
    String? writer,
    this.upgradedBytes,
  }) : writer =
           writer ??
           '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';

  final String? baseHash;
  final String writer;
  final Uint8List publicBytes;
  // In-memory only. When the old writer stopped before the public PUT,
  // adopt its edits without briefly publishing an obsolete chapter.
  final Uint8List? upgradedBytes;
  final SyncDocument document;
  String get targetHash => sha256.convert(publicBytes).toString();

  factory _Proposal.fromJson(Map<String, dynamic> json) {
    final bytes = Uint8List.fromList(utf8.encode(json['projection'] as String));
    final projection = WebDavSyncDocument.decode(bytes);
    final document = SyncDocument.fromJson(
      json['document'] as Map<String, dynamic>,
    );
    final actual = SyncSnapshot.fromBackup(projection.backup).values;
    bool matches({required bool legacyWall}) {
      final expected = SyncSnapshot.fromDocument(
        document,
        legacyWall: legacyWall,
      ).values;
      if (expected.length != actual.length) return false;
      for (final entry in expected.entries) {
        final value = actual[entry.key];
        if (syncJson(value) != syncJson(entry.value) &&
            !UpstreamWebDavExchange._isProjectedStat(
              document,
              entry.key,
              entry.value,
              value,
            )) {
          return false;
        }
      }
      return true;
    }

    // Validate a complete projection under one rule, never cherry-pick
    // winners per book. Keep the original bytes for base/target hash checks.
    final upgrade = !matches(legacyWall: false);
    if (upgrade && !matches(legacyWall: true)) {
      throw const FormatException('WebDAV 待提交文件与合并日志不一致');
    }
    return _Proposal(
      json['base'] as String?,
      bytes,
      document,
      writer: json['writer'] as String,
      upgradedBytes: upgrade
          ? UpstreamWebDavExchange._project(document, projection)
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'base': baseHash,
    'writer': writer,
    'projection': utf8.decode(publicBytes),
    'document': document.toJson(),
  };
}
