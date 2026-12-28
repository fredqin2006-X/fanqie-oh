import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_extras.dart';
import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'library_store.dart';
import 'portable_settings_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_underline_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';

/// Metadata for one local pre-restore / pre-sync rollback snapshot.
@immutable
class BackupSnapshotMeta {
  const BackupSnapshotMeta({
    required this.id,
    required this.createdAt,
    required this.reason,
    required this.summary,
    required this.sha256Hex,
    required this.byteLength,
    this.omittedDomains = const [],
  });

  final String id;
  final DateTime createdAt;
  final String reason;
  final String summary;
  final String sha256Hex;
  final int byteLength;
  final List<String> omittedDomains;

  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'reason': reason,
    'summary': summary,
    'sha256': sha256Hex,
    'byteLength': byteLength,
    if (omittedDomains.isNotEmpty) 'omittedDomains': omittedDomains,
  };

  static BackupSnapshotMeta? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final createdAt = raw['createdAt'];
    final reason = raw['reason'];
    final summary = raw['summary'];
    final sha256Hex = raw['sha256'];
    final byteLength = raw['byteLength'];
    if (id is! String ||
        id.isEmpty ||
        createdAt is! int ||
        reason is! String ||
        summary is! String ||
        sha256Hex is! String ||
        byteLength is! int) {
      return null;
    }
    final rawOmitted = raw['omittedDomains'];
    final omitted = rawOmitted is List
        ? List<String>.unmodifiable(rawOmitted.whereType<String>())
        : const <String>[];
    return BackupSnapshotMeta(
      id: id,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
      reason: reason,
      summary: summary,
      sha256Hex: sha256Hex,
      byteLength: byteLength,
      omittedDomains: omitted,
    );
  }
}

/// Manages local gzipped pre-restore / pre-sync rollback snapshots under
/// `<appSupport>/backup_snapshots/` with SHA-256 verification and max-10 retention.
///
/// Captures full local library/shelf/stats/groups/marks/rules/themes/allowlisted
/// settings (never credentials, tokens, passwords, or API keys).
class BackupSnapshotStore {
  BackupSnapshotStore({
    this.supportDirectoryProvider,
    this.maxSnapshots = 10,
    this.preferencesProvider,
    this.bookmarksReader,
    this.underlinesReader,
  });

  static final BackupSnapshotStore instance = BackupSnapshotStore();

  final Future<Directory> Function()? supportDirectoryProvider;
  final int maxSnapshots;
  final Future<SharedPreferences> Function()? preferencesProvider;
  final Future<List<ReaderBookmark>> Function()? bookmarksReader;
  final Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> selections})
  >
  Function()?
  underlinesReader;
  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  Future<void>? _serial;
  static final _random = Random.secure();
  static final _idPattern = RegExp(r'^[a-zA-Z0-9_-]{4,80}$');

  Future<T> _enqueue<T>(Future<T> Function() work) {
    final previous = _serial;
    final next = previous == null ? work() : previous.then((_) => work());
    late final Future<void> tail;
    void clear() {
      if (identical(_serial, tail)) _serial = null;
    }

    tail = next.then<void>((_) => clear(), onError: (Object _) => clear());
    _serial = tail;
    return next;
  }

  Future<Directory> _dir() async {
    final provider = supportDirectoryProvider;
    if (provider == null && Platform.environment['FLUTTER_TEST'] == 'true') {
      throw StateError('测试环境未注入快照目录');
    }
    final support = await (provider ?? getApplicationSupportDirectory)()
        .timeout(const Duration(seconds: 2));
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}backup_snapshots',
    );
    await dir.create(recursive: true);
    return dir;
  }

  File _indexFile(Directory dir) =>
      File('${dir.path}${Platform.pathSeparator}index.json');

  File _payloadFile(Directory dir, String id) =>
      File('${dir.path}${Platform.pathSeparator}$id.json.gz');

  Future<List<BackupSnapshotMeta>> _readIndex(Directory dir) async {
    final file = _indexFile(dir);
    if (!await file.exists()) return [];
    final String content;
    try {
      content = await file.readAsString(encoding: utf8);
    } catch (error) {
      throw FormatException('快照索引无法读取：$error');
    }
    final Object? raw;
    try {
      raw = jsonDecode(content);
    } catch (_) {
      throw const FormatException('快照索引已损坏，无法读取历史快照列表');
    }
    if (raw is! List) {
      throw const FormatException('快照索引格式无效，无法读取历史快照列表');
    }
    final items = <BackupSnapshotMeta>[];
    for (final entry in raw) {
      final meta = BackupSnapshotMeta.fromJson(entry);
      if (meta != null && _idPattern.hasMatch(meta.id)) {
        items.add(meta);
      }
    }
    if (raw.isNotEmpty && items.isEmpty) {
      throw const FormatException('快照索引内容已损坏，无法读取历史快照列表');
    }
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return items;
  }

  Future<void> _writeIndex(
    Directory dir,
    List<BackupSnapshotMeta> items,
  ) async {
    final file = _indexFile(dir);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode([for (final item in items) item.toJson()]),
      encoding: utf8,
      flush: true,
    );
    await tmp.rename(file.path);
  }

  Future<List<BackupSnapshotMeta>> list() => _enqueue(() async {
    final dir = await _dir();
    final items = await _readIndex(dir);
    final existing = <BackupSnapshotMeta>[];
    for (final item in items) {
      if (await _payloadFile(dir, item.id).exists()) {
        existing.add(item);
      }
    }
    return List.unmodifiable(existing);
  });

  /// Captures a full-fidelity gzipped local snapshot and prunes beyond [maxSnapshots].
  ///
  /// Optional stores that are unready or unreadable are explicitly omitted
  /// instead of recorded as empty collections so rollback never wipes live data
  /// for unknown domains.
  Future<BackupSnapshotMeta> capture({
    required String reason,
  }) => _enqueue(() async {
    final dir = await _dir();
    // Validate existing index before writing any payload so a corrupt index is
    // never silently overwritten and existing snapshot files never lose pointers.
    final existing = await _readIndex(dir);
    final library = LibraryStore.instance;
    final shelfStore = ShelfStore.instance;
    if (!library.isInitialized || !shelfStore.isReady) {
      throw StateError('本机数据尚未初始化，无法创建快照');
    }
    final libSnap = await library.backupSnapshot();
    final readTimeDays = library.readTimeSnapshot();
    final readTimeKinds = library.readTimeKindSnapshot();
    final shelfRecords = shelfStore.records();

    final omittedDomains = <String>[];
    final omittedLabels = <String>[];

    Map<String, dynamic>? groups;
    if (ShelfGroupStore.instance.isReady) {
      groups = ShelfGroupStore.instance.exportOrganization();
    } else {
      omittedDomains.add('groups');
      omittedLabels.add('分组');
    }

    List<ReaderBookmark>? bookmarks;
    if (ReaderBookmarkStore.hiveReady) {
      try {
        bookmarks =
            await (bookmarksReader ??
                ReaderBookmarkStore.instance.backupSnapshot)();
      } catch (_) {
        omittedDomains.add('bookmarks');
        omittedLabels.add('书签');
      }
    } else {
      omittedDomains.add('bookmarks');
      omittedLabels.add('书签');
    }

    List<ReaderUnderline>? paragraphs;
    List<ReaderRangeUnderline>? selections;
    if (ReaderUnderlineStore.hiveReady) {
      try {
        final underlines =
            await (underlinesReader ??
                ReaderUnderlineStore.instance.backupSnapshot)();
        paragraphs = underlines.paragraphs;
        selections = underlines.selections;
      } catch (_) {
        omittedDomains.add('underlines');
        omittedLabels.add('划线');
      }
    } else {
      omittedDomains.add('underlines');
      omittedLabels.add('划线');
    }

    TextReplacementsBackup? replacements;
    try {
      await TextReplacementStore.instance.load();
      if (TextReplacementStore.instance.loadFailed) {
        omittedDomains.add('textReplacements');
        omittedLabels.add('替换规则');
      } else {
        replacements = TextReplacementsBackup(
          enabled: TextReplacementStore.instance.snapshot.enabled,
          rules: TextReplacementStore.instance.snapshot.rules,
        );
      }
    } catch (_) {
      omittedDomains.add('textReplacements');
      omittedLabels.add('替换规则');
    }

    ThemeBackup? themes;
    PortableSettingsBackup? settings;
    try {
      final sp = await (preferencesProvider ?? SharedPreferences.getInstance)();
      try {
        themes = PortableSettingsStore.captureTheme(sp);
      } catch (_) {
        omittedDomains.add('themes');
        omittedLabels.add('主题');
      }
      try {
        settings = PortableSettingsStore.captureSettings(sp);
      } catch (_) {
        omittedDomains.add('settings');
        omittedLabels.add('设置');
      }
    } catch (_) {
      omittedDomains.addAll(const ['themes', 'settings']);
      omittedLabels.addAll(const ['主题', '设置']);
    }

    final now = DateTime.now();
    final id =
        'snap_${now.millisecondsSinceEpoch}_${_random.nextInt(1 << 24).toRadixString(16)}';

    final payload = <String, dynamic>{
      'format': 'fqapp.local-snapshot',
      'version': 1,
      'id': id,
      'createdAt': now.millisecondsSinceEpoch,
      'reason': reason,
      'shelf': [for (final r in shelfRecords) _encodeShelfRecord(r)],
      'history': libSnap.history,
      'watched': libSnap.watched,
      'readTimeDays': readTimeDays,
      'readTimeKinds': readTimeKinds,
      'groups': ?groups,
      if (bookmarks != null)
        'bookmarks': [for (final b in bookmarks) b.toMap()],
      if (paragraphs != null)
        'paragraphs': [for (final p in paragraphs) p.toMap()],
      if (selections != null)
        'selections': [for (final s in selections) s.toMap()],
      if (replacements != null) 'textReplacements': replacements.toJson(),
      if (themes != null) 'themes': themes.toJson(),
      if (settings != null) 'settings': settings.toJson(),
      if (omittedDomains.isNotEmpty) 'omittedDomains': omittedDomains,
    };

    final jsonBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final compressed = Uint8List.fromList(gzip.encode(jsonBytes));
    final digest = sha256.convert(compressed).toString();

    final target = _payloadFile(dir, id);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(compressed, flush: true);
    await tmp.rename(target.path);

    final markCount =
        (bookmarks?.length ?? 0) +
        (paragraphs?.length ?? 0) +
        (selections?.length ?? 0);
    final summary =
        '${shelfRecords.length} 收藏 · ${libSnap.history.length} 进度 · '
        '${readTimeDays.length} 统计 · ${replacements?.rules.length ?? 0} 规则 · '
        '$markCount 标记'
        '${omittedLabels.isEmpty ? '' : ' · 未包含：${omittedLabels.join('、')}'}';

    final meta = BackupSnapshotMeta(
      id: id,
      createdAt: now,
      reason: reason,
      summary: summary,
      sha256Hex: digest,
      byteLength: compressed.length,
      omittedDomains: List<String>.unmodifiable(omittedDomains),
    );

    final next = [meta, ...existing];
    if (next.length > maxSnapshots) {
      final removed = next.sublist(maxSnapshots);
      next.removeRange(maxSnapshots, next.length);
      for (final stale in removed) {
        try {
          final f = _payloadFile(dir, stale.id);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
    await _writeIndex(dir, next);
    changes.value++;
    return meta;
  });

  /// Verifies integrity and rolls back ALL captured local stores to [snapshotId].
  Future<void> rollback(String snapshotId) => _enqueue(() async {
    if (!_idPattern.hasMatch(snapshotId)) {
      throw const FormatException('快照标识无效');
    }
    final dir = await _dir();
    final index = await _readIndex(dir);
    BackupSnapshotMeta? meta;
    for (final item in index) {
      if (item.id == snapshotId) {
        meta = item;
        break;
      }
    }
    if (meta == null) throw StateError('找不到指定的快照记录');
    final file = _payloadFile(dir, snapshotId);
    if (!await file.exists()) throw StateError('快照文件已丢失');

    final compressed = await file.readAsBytes();
    final digest = sha256.convert(compressed).toString();
    if (digest != meta.sha256Hex) {
      throw const FormatException('快照校验失败（SHA-256 不匹配），已取消回滚');
    }

    final decoded = jsonDecode(utf8.decode(gzip.decode(compressed)));
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'fqapp.local-snapshot' ||
        decoded['version'] != 1) {
      throw const FormatException('快照格式不受支持');
    }

    final shelf = <ShelfRecord>[
      for (final raw in (decoded['shelf'] as List? ?? const []))
        ?_decodeShelfRecord(raw),
    ];
    final history = <Map<String, dynamic>>[
      for (final raw in (decoded['history'] as List? ?? const []))
        if (raw is Map) Map<String, dynamic>.from(raw),
    ];
    final watched = <String, Map<String, int>>{};
    final rawWatched = decoded['watched'];
    if (rawWatched is Map) {
      for (final entry in rawWatched.entries) {
        if (entry.value is Map) {
          watched[entry.key.toString()] = {
            for (final ep in (entry.value as Map).entries)
              ep.key.toString(): (ep.value as num).toInt(),
          };
        }
      }
    }
    final readTimeDays = <String, Map<String, double>>{};
    final rawDays = decoded['readTimeDays'];
    if (rawDays is Map) {
      for (final entry in rawDays.entries) {
        if (entry.value is Map) {
          readTimeDays[entry.key.toString()] = {
            for (final day in (entry.value as Map).entries)
              if (day.value is num)
                day.key.toString(): (day.value as num).toDouble(),
          };
        }
      }
    }
    final readTimeKinds = <String, String>{};
    final rawKinds = decoded['readTimeKinds'];
    if (rawKinds is Map) {
      for (final entry in rawKinds.entries) {
        if (entry.value is String) {
          readTimeKinds[entry.key.toString()] = entry.value as String;
        }
      }
    }

    final omitted =
        (decoded['omittedDomains'] as List?)?.whereType<String>().toSet() ??
        const <String>{};

    final hasGroups = decoded['groups'] is Map && !omitted.contains('groups');
    final groups = hasGroups
        ? Map<String, dynamic>.from(decoded['groups'] as Map)
        : const <String, dynamic>{};

    final hasBookmarks =
        decoded['bookmarks'] is List && !omitted.contains('bookmarks');
    final bookmarks = hasBookmarks
        ? <ReaderBookmark>[
            for (final raw in decoded['bookmarks'] as List)
              ?ReaderBookmark.fromMap(raw),
          ]
        : const <ReaderBookmark>[];
    final hasUnderlines =
        decoded['paragraphs'] is List &&
        decoded['selections'] is List &&
        !omitted.contains('underlines');
    final paragraphs = hasUnderlines
        ? <ReaderUnderline>[
            for (final raw in decoded['paragraphs'] as List)
              ?ReaderUnderline.fromMap(raw),
          ]
        : const <ReaderUnderline>[];
    final selections = hasUnderlines
        ? <ReaderRangeUnderline>[
            for (final raw in decoded['selections'] as List)
              ?ReaderRangeUnderline.fromMap(raw),
          ]
        : const <ReaderRangeUnderline>[];

    final hasReplacements =
        decoded['textReplacements'] != null &&
        !omitted.contains('textReplacements');
    final replacements = hasReplacements
        ? TextReplacementsBackup.fromJson(decoded['textReplacements'])
        : const TextReplacementsBackup();
    final hasThemes = decoded['themes'] != null && !omitted.contains('themes');
    final themes = hasThemes
        ? ThemeBackup.fromJson(decoded['themes'])
        : const ThemeBackup();
    final hasSettings =
        decoded['settings'] != null && !omitted.contains('settings');
    final settings = hasSettings
        ? PortableSettingsBackup.fromJson(
            decoded['settings'],
            allowlist: PortableSettingsStore.allowlist,
          )
        : const PortableSettingsBackup();

    // Preflight core stores and optional payloads before committing rollback.
    if (!LibraryStore.instance.isInitialized || !ShelfStore.instance.isReady) {
      throw StateError('本机数据尚未初始化，无法回滚快照');
    }
    if (hasReplacements) {
      await TextReplacementEngine.instance.validateRules(replacements.rules);
    }
    SharedPreferences? sp;
    if (hasThemes || hasSettings) {
      sp = await (preferencesProvider ?? SharedPreferences.getInstance)();
    }

    // Commit rollback only for domains that were actually captured cleanly.
    await ShelfStore.instance.replaceAllForRollback(shelf);
    await LibraryStore.instance.replaceAllForRollback(
      history: history,
      watched: watched,
      readTimeDays: readTimeDays,
      readTimeKinds: readTimeKinds,
    );
    if (hasGroups && ShelfGroupStore.instance.isReady) {
      await ShelfGroupStore.instance.replaceOrganizationForRollback(groups);
    }
    if (hasBookmarks && ReaderBookmarkStore.hiveReady) {
      await ReaderBookmarkStore.instance.replaceAllForRollback(bookmarks);
    }
    if (hasUnderlines && ReaderUnderlineStore.hiveReady) {
      await ReaderUnderlineStore.instance.replaceAllForRollback(
        paragraphs: paragraphs,
        selections: selections,
      );
    }
    if (hasReplacements) {
      await TextReplacementStore.instance.replaceForRollback(replacements);
    }
    if (sp != null) {
      if (hasThemes) {
        await PortableSettingsStore.applyTheme(sp, themes, replace: true);
      }
      if (hasSettings) {
        await PortableSettingsStore.applySettings(sp, settings, replace: true);
      }
      await PortableSettingsStore.reloadAllInMemoryStores(sp);
    }
  });

  Future<void> delete(String snapshotId) => _enqueue(() async {
    if (!_idPattern.hasMatch(snapshotId)) return;
    final dir = await _dir();
    final existing = await _readIndex(dir);
    final next = [
      for (final item in existing)
        if (item.id != snapshotId) item,
    ];
    await _writeIndex(dir, next);
    final file = _payloadFile(dir, snapshotId);
    if (await file.exists()) await file.delete();
    changes.value++;
  });

  static Map<String, dynamic> _encodeShelfRecord(ShelfRecord record) => {
    'id': record.item.id,
    'kind': record.item.kind,
    'title': record.item.title,
    'cover': record.item.cover,
    'author': record.item.author,
    'badge': record.item.badge,
    'ep': record.item.ep,
    if (record.item.source != ShelfIdentity.fanqie)
      'source': record.item.source,
    if (record.item.intro.isNotEmpty) 'intro': record.item.intro,
    if (record.item.categories.isNotEmpty) 'categories': record.item.categories,
    if (record.item.creationStatus >= 0)
      'creationStatus': record.item.creationStatus,
    if (record.item.wordNumber > 0) 'wordNumber': record.item.wordNumber,
    if (record.item.seriesId != null) 'seriesId': record.item.seriesId,
    if (record.item.episodeId != null) 'episodeId': record.item.episodeId,
    'addedAt': record.addedAt.millisecondsSinceEpoch,
    if (record.pinned) 'pinnedAt': record.pinnedAt,
    if (record.note.isNotEmpty) 'note': record.note,
    if (record.editedFields.isNotEmpty)
      'editedFields': [
        for (final field in record.editedFields)
          if (ShelfRecord.editableFields.contains(field)) field,
      ]..sort(),
  };

  static ShelfRecord? _decodeShelfRecord(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    final title = raw['title']?.toString() ?? '';
    if (id.isEmpty && title.isEmpty) return null;
    final item = MediaItem(
      id: id,
      title: title.isEmpty ? '未知作品' : title,
      cover: raw['cover']?.toString() ?? '',
      author: raw['author']?.toString() ?? '',
      badge: raw['badge']?.toString() ?? '',
      ep: raw['ep']?.toString() ?? '',
      kind: raw['kind']?.toString() ?? 'book',
      source: raw['source']?.toString() ?? ShelfIdentity.fanqie,
      intro: raw['intro']?.toString() ?? '',
      categories: [
        if (raw['categories'] is List)
          for (final c in raw['categories'] as List)
            if (c is String && c.isNotEmpty) c,
      ],
      creationStatus: raw['creationStatus'] is num
          ? (raw['creationStatus'] as num).toInt()
          : -1,
      wordNumber: raw['wordNumber'] is num
          ? (raw['wordNumber'] as num).toInt()
          : 0,
      seriesId: raw['seriesId']?.toString(),
      episodeId: raw['episodeId']?.toString(),
    );
    final added = raw['addedAt'];
    final addedAt = added is num && added.isFinite && added >= 0
        ? DateTime.fromMillisecondsSinceEpoch(added.toInt())
        : DateTime.fromMillisecondsSinceEpoch(0);
    final rawPinned = raw['pinnedAt'];
    final pinnedAt = rawPinned is num && rawPinned.isFinite && rawPinned > 0
        ? rawPinned.toInt()
        : null;
    final note = raw['note'] is String ? raw['note'] as String : '';
    final editedFields = <String>{
      if (raw['editedFields'] is List)
        for (final entry in raw['editedFields'] as List)
          if (entry is String && ShelfRecord.editableFields.contains(entry))
            entry,
    };
    return ShelfRecord(
      item: item,
      addedAt: addedAt,
      pinnedAt: pinnedAt,
      note: note,
      editedFields: editedFields,
    );
  }
}
