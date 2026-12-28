import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../models/shuqi_book.dart';
import 'cover_url_expiry.dart';
import 'app_hive.dart';

/// One 加入书架 record.
class ShelfRecord {
  static const editableFields = <String>{
    'title',
    'author',
    'cover',
    'intro',
    'categories',
    'note',
  };

  final MediaItem item;
  final DateTime addedAt;

  /// Epoch milliseconds when the book was pinned to the top of the shelf.
  /// Null (or <= 0) means unpinned.
  final int? pinnedAt;

  /// Optional user note attached to this bookshelf entry.
  final String note;

  /// Metadata fields explicitly edited by the user; prevents upstream syncs
  /// (e.g. Fanqie enrichment) from silently overwriting custom edits.
  final Set<String> editedFields;

  const ShelfRecord({
    required this.item,
    required this.addedAt,
    this.pinnedAt,
    this.note = '',
    this.editedFields = const <String>{},
  });

  bool get pinned => pinnedAt != null && pinnedAt! > 0;

  ShelfRecord copyWith({
    MediaItem? item,
    DateTime? addedAt,
    Object? pinnedAt = _shelfRecordSentinel,
    String? note,
    Set<String>? editedFields,
  }) => ShelfRecord(
    item: item ?? this.item,
    addedAt: addedAt ?? this.addedAt,
    pinnedAt: identical(pinnedAt, _shelfRecordSentinel)
        ? this.pinnedAt
        : pinnedAt as int?,
    note: note ?? this.note,
    editedFields: editedFields ?? this.editedFields,
  );
}

const Object _shelfRecordSentinel = Object();

/// The device-local 加入书架 collection.
///
/// The official client keeps this on the account: the shelf's 书架 tab lists
/// the favourites that sync across devices, and short dramas reach it through
/// 追剧. The backend has no favourites endpoint and this app has no login, so the
/// shelf is a Hive box next to the reading history instead. Records carry the
/// same fields the history does, so one set of cards renders both.
///
/// Note: 官方把「加入书架 / 追剧」存在账号上，这里退化为本地集合；理由与被否掉的
/// 方案见 .agents/notes/implemented/feature/2026-09-20-official-bookshelf.md
class ShelfStore {
  ShelfStore._();

  static final ShelfStore instance = ShelfStore._();

  static const boxName = 'shelf';

  Box<dynamic>? _box;
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  /// Bumps on every write; the shelf page rebuilds from it.
  ValueListenable<int> get listenable => _revision;

  bool get isReady => _openBox != null;

  /// The box, but only while it is usable. A closed box (Hive.close() between
  /// test cases, a failed reopen) reads as "no local shelf" instead of throwing
  /// out of every card on the page.
  Box<dynamic>? get _openBox {
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  /// The stable key of one shelf entry. The series id wins over the item id for
  /// the same reason the detail page prefers it: a short drama can be opened
  /// from a single episode and must still land on the series.
  ///
  /// The source is part of the identity: a 书旗 book shares numeric ids with
  /// 番茄 books, and without the prefix one would look like the other. The
  /// fanqie prefix is omitted so every existing record keeps its exact key.
  static String keyFor(String kind, String id, {String source = 'fanqie'}) =>
      ShelfIdentity.storageKeyFor(kind, id, source: source);

  static String keyOf(MediaItem item) => ShelfIdentity.storageKeyOf(item);

  /// The source-qualified identity without the `shelf_v1:` storage prefix.
  static String contentKeyOf(MediaItem item) =>
      ShelfIdentity.contentKeyOf(item);

  Future<void> init() async {
    if (_openBox != null) return;
    final box = await AppHive.openBox<dynamic>(Hive, boxName);
    await _migrateShuqiReaderEntries(box);
    await _migrateDottedPluginEntries(box);
    _box = box;
    _revision.value++;
  }

  Future<void> _migrateDottedPluginEntries(Box<dynamic> box) async {
    final additions = <String, dynamic>{};
    final oldKeys = <dynamic>[];
    for (final key in box.keys.toList(growable: false)) {
      final rawValue = box.get(key);
      if (key is! String || rawValue is! Map) continue;
      final raw = Map<dynamic, dynamic>.from(rawValue);
      final source = raw['source'];
      final kind = raw['kind'];
      final id = raw['id'];
      if (source is! String ||
          !source.contains('.') ||
          !ShelfIdentity.isValidSource(source) ||
          kind is! String ||
          !ShelfIdentity.kinds.contains(kind) ||
          id is! String ||
          id.isEmpty) {
        continue;
      }

      final seriesId = raw['seriesId'];
      final contentId = seriesId is String && seriesId.isNotEmpty
          ? seriesId
          : id;
      // Before dotted plugin IDs were accepted, these records were physically
      // stored as Fanqie keys. Move only records whose old key proves that exact
      // normalization path; unrelated or malformed records stay untouched.
      if (key != keyFor(kind, contentId)) continue;
      final target = keyFor(kind, contentId, source: source);
      if (target == key) continue;

      if (box.containsKey(target)) {
        final canonicalValue = box.get(target);
        if (canonicalValue is! Map ||
            !_sameShelfIdentity(
              canonicalValue,
              target,
              source: source,
              kind: kind,
              contentId: contentId,
            )) {
          // A conflicting physical record is ambiguous. Keep both originals;
          // never delete or merge data solely because a key collides.
          continue;
        }
        additions[target] = _mergePluginShelfRecords(
          raw,
          Map<dynamic, dynamic>.from(canonicalValue),
          source,
        );
      } else {
        additions[target] = raw;
      }
      oldKeys.add(key);
    }

    if (oldKeys.isEmpty) return;
    if (additions.isNotEmpty) await box.putAll(additions);
    // Flush the source-qualified copy before deleting any old physical key.
    await box.flush();
    await box.deleteAll(oldKeys);
    await box.flush();
  }

  bool _sameShelfIdentity(
    Map<dynamic, dynamic> raw,
    String storageKey, {
    required String source,
    required String kind,
    required String contentId,
  }) {
    final item = _itemFrom(raw, storageKey: storageKey);
    if (item == null) return false;
    final itemContentId = item.seriesId?.isNotEmpty == true
        ? item.seriesId!
        : item.id;
    return item.source == source &&
        item.kind == kind &&
        itemContentId == contentId;
  }

  Map<dynamic, dynamic> _mergePluginShelfRecords(
    Map<dynamic, dynamic> legacy,
    Map<dynamic, dynamic> canonical,
    String source,
  ) {
    final merged = <dynamic, dynamic>{...legacy, ...canonical};
    final legacyEdited = _editedFields(legacy);
    final canonicalEdited = _editedFields(canonical);
    final allEdited = <String>{...legacyEdited, ...canonicalEdited};
    for (final field in legacyEdited.difference(canonicalEdited)) {
      if (legacy.containsKey(field)) {
        merged[field] = legacy[field];
      } else {
        merged.remove(field);
      }
    }

    final oldNote = legacy['note'];
    final newNote = canonical['note'];
    if (!canonicalEdited.contains('note') &&
        oldNote is String &&
        oldNote.isNotEmpty) {
      if (newNote is! String || newNote.isEmpty) {
        merged['note'] = oldNote;
      } else if (newNote != oldNote) {
        merged['note'] = '$oldNote\n$newNote';
      }
    }

    final legacyPin = _pinnedAt(legacy);
    final canonicalPin = _pinnedAt(canonical);
    final pins = [?legacyPin, ?canonicalPin];
    if (pins.isEmpty) {
      merged.remove('pinnedAt');
    } else {
      merged['pinnedAt'] = pins.reduce((a, b) => a < b ? a : b);
    }

    final addedAt = [
      if (_addedAt(legacy).millisecondsSinceEpoch > 0)
        _addedAt(legacy).millisecondsSinceEpoch,
      if (_addedAt(canonical).millisecondsSinceEpoch > 0)
        _addedAt(canonical).millisecondsSinceEpoch,
    ];
    if (addedAt.isNotEmpty) {
      merged['addedAt'] = addedAt.reduce((a, b) => a < b ? a : b);
    }
    if (allEdited.isNotEmpty) {
      merged['editedFields'] = allEdited.toList()..sort();
    } else {
      merged.remove('editedFields');
    }
    merged['source'] = source;
    return merged;
  }

  Future<void> _migrateShuqiReaderEntries(Box<dynamic> box) async {
    final readerId = RegExp(r'^shuqi:([0-9]+)$');
    final additions = <String, dynamic>{};
    final oldKeys = <String>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (key is! String || raw is! Map || raw['kind'] != 'book') continue;
      final id = raw['id'];
      if (id is! String || key != keyFor('book', id)) continue;
      final bookId = readerId.firstMatch(id)?.group(1);
      if (bookId == null || !ShelfIdentity.isValidContentId(bookId)) continue;
      if ((raw['source'] != null && raw['source'] != ShelfIdentity.fanqie) ||
          raw['seriesId'] != null ||
          raw['episodeId'] != null) {
        continue;
      }
      final target = keyFor('book', bookId, source: shuqiSourceId);
      if (box.containsKey(target)) {
        final existing = box.get(target);
        final item = existing is Map
            ? _itemFrom(existing, storageKey: target)
            : null;
        if (item == null ||
            item.id != bookId ||
            item.kind != 'book' ||
            !isShuqiItem(item) ||
            item.seriesId != null ||
            item.episodeId != null) {
          continue;
        }
      } else {
        additions[target] = {...raw, 'id': bookId, 'source': shuqiSourceId};
      }
      oldKeys.add(key);
    }
    if (oldKeys.isNotEmpty) {
      // Older readers saved their session ID as a fanqie shelf entry (#270).
      // Keep addedAt and any canonical record; flush before removing old keys
      // so an interrupted migration can retry without losing the book.
      if (additions.isNotEmpty) await box.putAll(additions);
      await box.flush();
      await box.deleteAll(oldKeys);
    }
    await box.flush();
  }

  bool contains(String kind, String id, {String source = 'fanqie'}) {
    final value = _openBox?.get(keyFor(kind, id, source: source));
    return value is Map;
  }

  bool containsItem(MediaItem item) => _openBox?.get(keyOf(item)) is Map;

  ShelfRecord? recordOfKey(String storageKey) {
    final raw = _openBox?.get(storageKey);
    if (raw is! Map) return null;
    return _recordFrom(raw, storageKey: storageKey);
  }

  ShelfRecord? recordOf(MediaItem item) => recordOfKey(keyOf(item));

  /// Newest first. Callers that need the official ordering (置顶 → 最近阅读)
  /// sort further; this is only the storage order.
  List<ShelfRecord> records() {
    final box = _openBox;
    if (box == null) return const [];
    final records = <ShelfRecord>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw is! Map) continue;
      final record = _recordFrom(raw, storageKey: key.toString());
      if (record == null) continue;
      records.add(record);
    }
    records.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return records;
  }

  /// Toggles pin state for [item]. Returns `true` when pinned afterwards.
  Future<bool> togglePin(MediaItem item) async {
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    final current = recordOfKey(key);
    if (current == null) return false;
    final nextPinnedAt = current.pinned
        ? null
        : DateTime.now().millisecondsSinceEpoch;
    final updated = current.copyWith(pinnedAt: nextPinnedAt);
    await box.put(key, _recordOfRecord(updated));
    _revision.value++;
    return updated.pinned;
  }

  /// Sets pin state for all matching shelf [storageKeys] in one batch.
  Future<void> setPinnedKeys(
    Iterable<String> storageKeys, {
    required bool pinned,
  }) async {
    final box = _openBox;
    if (box == null) return;
    final base = DateTime.now().millisecondsSinceEpoch;
    final writes = <String, dynamic>{};
    var offset = 0;
    for (final key in storageKeys) {
      final current = recordOfKey(key);
      if (current == null) continue;
      if (current.pinned == pinned) continue;
      final next = current.copyWith(pinnedAt: pinned ? base + offset++ : null);
      writes[key] = _recordOfRecord(next);
    }
    if (writes.isEmpty) return;
    await box.putAll(writes);
    _revision.value++;
  }

  /// Persists edits to an existing shelf record while keeping its identity key.
  Future<void> updateRecord(ShelfRecord record) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final key = keyOf(record.item);
    await box.put(key, _recordOfRecord(record));
    _revision.value++;
  }

  /// Adds the item, or removes it when it is already on the shelf.
  /// Returns true when the item is on the shelf afterwards.
  Future<bool> toggle(MediaItem item) async {
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    if (box.get(key) is Map) {
      await box.delete(key);
      _revision.value++;
      return false;
    }
    await box.put(key, _recordOf(item, DateTime.now()));
    _revision.value++;
    return true;
  }

  Future<void> add(MediaItem item) async {
    final box = _openBox;
    if (box == null) return;
    await box.put(keyOf(item), _recordOf(item, DateTime.now()));
    _revision.value++;
  }

  Future<void> removeKeys(Iterable<String> keys) async {
    final box = _openBox;
    if (box == null) return;
    final known = keys.toSet();
    if (known.isEmpty) return;
    await box.deleteAll(known.where(box.containsKey));
    _revision.value++;
  }

  /// 撤销「移出书架」：把记录按**原 addedAt** 写回（`_recordOf` 含 addedAt
  /// 字段，schema 不变）。页面在移出前把选中的 [ShelfRecord] 暂存在内存
  /// 闭包里，SnackBar 撤销时调这里恢复。
  ///
  /// 仅内存级：进程死亡即失效，诚实不做伪恢复。
  Future<void> restoreAll(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) return;
    var wrote = false;
    for (final record in records) {
      await box.put(keyOf(record.item), _recordOfRecord(record));
      wrote = true;
    }
    if (wrote) _revision.value++;
  }

  Future<void> clear() async {
    final box = _openBox;
    if (box == null) return;
    await box.clear();
    _revision.value++;
  }

  /// Replaces the entire local shelf box atomically (used for snapshot rollback).
  Future<void> replaceAllForRollback(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    await box.clear();
    final writes = {
      for (final record in records) keyOf(record.item): _recordOfRecord(record),
    };
    if (writes.isNotEmpty) await box.putAll(writes);
    await box.flush();
    _revision.value++;
  }

  /// The check and putAll are synchronous up to the first await, so another
  /// shelf action cannot slip between the check and Hive's in-memory update.
  Future<int> mergeBackup(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final missing = {
      for (final record in records)
        if (box.get(keyOf(record.item)) is! Map)
          keyOf(record.item): _recordOfRecord(record),
    };
    if (missing.isEmpty) {
      // A retry after a failed flush must still retry durable persistence.
      await box.flush();
      return 0;
    }
    try {
      await box.putAll(missing);
      await box.flush();
    } finally {
      // A failed disk write can still have changed part of the visible box.
      _revision.value++;
    }
    return missing.length;
  }

  /// Reuses the same shelf keys and card model. Enrich existing cards while
  /// preserving the user's local shelf ordering and collection membership.
  Future<int> mergeFanqie(Iterable<ShelfRecord> records) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final writes = <String, dynamic>{};
    for (final record in records) {
      final key = keyOf(record.item);
      final old = writes[key] ?? box.get(key);
      final next = _recordOfRecord(record);
      if (old is Map) {
        next['addedAt'] = old['addedAt'];
        if (old['pinnedAt'] != null) next['pinnedAt'] = old['pinnedAt'];
        if (old['note'] is String && (old['note'] as String).isNotEmpty) {
          next['note'] = old['note'];
        }
        final edited = _editedFields(old);
        if (edited.isNotEmpty) {
          next['editedFields'] = edited.toList()..sort();
          for (final field in edited) {
            if (old.containsKey(field)) {
              next[field] = old[field];
            } else {
              next.remove(field);
            }
          }
        }
        for (final field in ['title', 'cover', 'author', 'badge', 'ep']) {
          if (edited.contains(field)) continue;
          final nextVal = next[field];
          final oldVal = old[field];
          final nextMissing =
              nextVal == '' || (field == 'title' && nextVal == '未知作品');
          final oldUsable =
              oldVal is String &&
              oldVal.isNotEmpty &&
              (field != 'title' || oldVal != '未知作品');
          if (nextMissing && oldUsable) {
            next[field] = oldVal;
          }
        }
      }
      writes[key] = next;
    }
    if (writes.isEmpty) return 0;
    try {
      await box.putAll(writes);
      await box.flush();
    } finally {
      _revision.value++;
    }
    return writes.length;
  }

  /// Backfills missing title/cover/author on an existing shelf record (for
  /// example, books imported without detail metadata) without overwriting
  /// user-edited fields or already-populated real values.
  ///
  /// For `cover`, an expired/expiring signed CDN URL (`x-expires`) is refreshed
  /// automatically; when [refreshCover] is `true` (fresh metadata from detail
  /// or update probes), a non-user-edited remote cover is also updated when the
  /// upstream asset URL changes.
  Future<bool> backfillMetadata(
    MediaItem item, {
    String? title,
    String? cover,
    String? author,
    String? ep,
    bool refreshCover = false,
    DateTime? now,
  }) async {
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    final old = box.get(key);
    if (old is! Map) return false;
    final edited = _editedFields(old);
    final next = Map<String, dynamic>.from(old);
    var changed = false;

    void maybeFill(String field, String? incoming) {
      if (edited.contains(field)) return;
      final value = incoming?.trim() ?? '';
      if (value.isEmpty || (field == 'title' && value == '未知作品')) return;
      final current = next[field]?.toString().trim() ?? '';
      final missing =
          current.isEmpty || (field == 'title' && current == '未知作品');
      if (!missing) return;
      next[field] = value;
      changed = true;
    }

    maybeFill('title', title);
    if (!edited.contains('cover')) {
      final incomingCover = cover?.trim() ?? '';
      final currentCover = next['cover']?.toString().trim() ?? '';
      if (shouldReplaceShelfCover(
        currentCover,
        incomingCover,
        allowReplaceValid: refreshCover,
        now: now,
      )) {
        next['cover'] = incomingCover;
        changed = true;
      }
    }
    maybeFill('author', author);
    maybeFill('ep', ep);
    if (!changed) return false;
    await box.put(key, next);
    _revision.value++;
    return true;
  }

  /// One in-memory Hive batch: a user toggle after this starts wins naturally.
  /// Null placeholders hide removed entries without an await/delete race.
  Future<bool> applySyncedRecords({
    required List<ShelfRecord> incoming,
    required bool Function(List<ShelfRecord>) acceptsCurrent,
  }) async {
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final current = records();
    if (!acceptsCurrent(current)) return false;
    final writes = <String, dynamic>{
      for (final record in incoming)
        if (record.item.source == ShelfIdentity.fanqie)
          keyOf(record.item): _recordOfRecord(record),
    };
    for (final record in current) {
      if (record.item.source != ShelfIdentity.fanqie ||
          (record.item.seriesId ?? record.item.id).startsWith('local_')) {
        continue;
      }
      writes.putIfAbsent(keyOf(record.item), () => null);
    }
    await box.putAll(writes);
    await box.flush();
    _revision.value++;
    return true;
  }

  static Map<String, dynamic> _recordOfRecord(ShelfRecord record) => _recordOf(
    record.item,
    record.addedAt,
    pinnedAt: record.pinnedAt,
    note: record.note,
    editedFields: record.editedFields,
  );

  static Map<String, dynamic> _recordOf(
    MediaItem item,
    DateTime addedAt, {
    int? pinnedAt,
    String note = '',
    Set<String> editedFields = const <String>{},
  }) {
    final normalizedEdited = [
      for (final field in editedFields)
        if (ShelfRecord.editableFields.contains(field)) field,
    ]..sort();
    return {
      'id': item.id,
      'kind': item.kind,
      'title': item.title,
      'cover': item.cover,
      'author': item.author,
      'badge': item.badge,
      'ep': item.ep,
      // 番茄是默认来源，省略字段让旧记录形状保持不变。
      if (item.source != 'fanqie') 'source': item.source,
      if (item.intro.isNotEmpty) 'intro': item.intro,
      if (item.categories.isNotEmpty) 'categories': item.categories,
      if (item.creationStatus >= 0) 'creationStatus': item.creationStatus,
      if (item.wordNumber > 0) 'wordNumber': item.wordNumber,
      'seriesId': item.seriesId,
      'episodeId': item.episodeId,
      'addedAt': addedAt.millisecondsSinceEpoch,
      if (pinnedAt != null && pinnedAt > 0) 'pinnedAt': pinnedAt,
      if (note.isNotEmpty) 'note': note,
      if (normalizedEdited.isNotEmpty) 'editedFields': normalizedEdited,
    };
  }

  static ShelfRecord? _recordFrom(
    Map<dynamic, dynamic> raw, {
    String? storageKey,
  }) {
    // The storage key carries the source prefix for non-fanqie records;
    // passing it through lets a legacy record that never wrote `source`
    // heal its source instead of being read as a 番茄 book.
    final item = _itemFrom(raw, storageKey: storageKey);
    if (item == null) return null;
    return ShelfRecord(
      item: item,
      addedAt: _addedAt(raw),
      pinnedAt: _pinnedAt(raw),
      note: raw['note'] is String ? raw['note'] as String : '',
      editedFields: _editedFields(raw),
    );
  }

  static int? _pinnedAt(Map<dynamic, dynamic> raw) {
    final value = raw['pinnedAt'];
    const maxMilliseconds = 8640000000000000;
    return value is num &&
            value.isFinite &&
            value > 0 &&
            value <= maxMilliseconds
        ? value.toInt()
        : null;
  }

  static Set<String> _editedFields(Map<dynamic, dynamic> raw) {
    final value = raw['editedFields'];
    if (value is! List) return const <String>{};
    final result = <String>{
      for (final entry in value)
        if (entry is String && ShelfRecord.editableFields.contains(entry))
          entry,
    };
    return result.isEmpty ? const <String>{} : Set.unmodifiable(result);
  }

  static DateTime _addedAt(Map<dynamic, dynamic> raw) {
    final value = raw['addedAt'];
    // The backup contract uses epoch 0 for an unknown collection time.
    const maxMilliseconds = 8640000000000000;
    return value is num &&
            value.isFinite &&
            value >= 0 &&
            value <= maxMilliseconds
        ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
        : DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// A broken record must not take the whole shelf down with it: unknown shapes
  /// are skipped, which is the same rule the history list follows.
  ///
  /// The source is resolved in three steps: an explicit valid `source` field,
  /// then the source prefix of the storage key (self-healing for records
  /// written before that field existed), then fanqie.
  static MediaItem? _itemFrom(Map<dynamic, dynamic> raw, {String? storageKey}) {
    final id = raw['id']?.toString() ?? '';
    final title = raw['title']?.toString() ?? '';
    if (id.isEmpty && title.isEmpty) return null;
    final recordedSource = raw['source']?.toString() ?? '';
    final source =
        recordedSource.isNotEmpty && ShelfIdentity.isValidSource(recordedSource)
        ? recordedSource
        : _sourceFromStorageKey(storageKey);
    return MediaItem(
      id: id,
      title: title.isEmpty ? '未知作品' : title,
      cover: raw['cover']?.toString() ?? '',
      author: raw['author']?.toString() ?? '',
      badge: raw['badge']?.toString() ?? '',
      ep: raw['ep']?.toString() ?? '',
      kind: raw['kind']?.toString() ?? 'book',
      source: source,
      intro: raw['intro']?.toString() ?? '',
      categories: [
        if (raw['categories'] is List)
          for (final value in raw['categories'] as List)
            if (value is String && value.isNotEmpty) value,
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
  }

  static String _sourceFromStorageKey(String? storageKey) {
    if (storageKey == null) return 'fanqie';
    final contentKey = storageKey.startsWith(ShelfIdentity.storagePrefix)
        ? storageKey.substring(ShelfIdentity.storagePrefix.length)
        : storageKey;
    return ShelfIdentity.parseContentKey(contentKey)?.source ?? 'fanqie';
  }
}
