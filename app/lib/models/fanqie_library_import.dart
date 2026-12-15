/// Credential-free projection shared by Android import and the local converter.
/// Only explicit novel records enter the reader; audio/comic identities differ.
library;

import 'media_item.dart';

bool resolveFanqieChapter(Map<String, dynamic> record, List<Chapter> chapters) {
  final chapterId = record['chapterId'];
  if (chapterId == null) return false;
  final index = chapters.indexWhere((c) => c.itemId == chapterId);
  if (index < 0) return false;
  record['episode'] = index;
  record['progress'] = index / chapters.length;
  record['ep'] = '第 ${index + 1} 章';
  return true;
}

class FanqieLibraryImport {
  final Map<String, Map<String, dynamic>> _books = {};
  final Map<String, Map<String, dynamic>> _positions = {};
  final Set<String> _shelfIds = {};
  final Set<String> _deletedShelfIds = {};
  // Issue #3: Fanqie bookshelf folders become local shelf groups on import.
  // Folder ids map to names; books map to a folder id or `name:<folder>`.
  final Map<String, String> _folderNames = {};
  final Map<String, String> _bookFolders = {};
  bool _hasShelfSource = false;
  bool _shelfSourceFailed = false;
  int received = 0;
  int failed = 0;
  int skipped = 0;

  static bool _isShelfResource(Object? resource) =>
      resource == 'shelf_list' ||
      resource == 'shelf_info' ||
      resource == 'folder_detail';

  static bool _isDeleted(Map raw) =>
      raw['is_delete'] == true || raw['is_delete'] == 1;

  void addSource(Map<String, dynamic> source) {
    final resource = source['resource'];
    if (source['status'] != 'received') {
      failed++;
      if (_isShelfResource(resource)) _shelfSourceFailed = true;
      return;
    }
    received++;
    final payload = source['payload'];
    if (payload is! Map || !const [0, '0'].contains(payload['code'])) {
      if (_isShelfResource(resource)) _shelfSourceFailed = true;
      return;
    }
    final data = payload['data'];
    if (resource == 'book_detail') {
      if (data is Map) _metadata(data);
      return;
    }
    if (resource == 'history' && data is Map) {
      for (final raw in data['data_list'] as List? ?? const []) {
        if (raw is! Map) continue;
        if (!_novel(raw) || _isDeleted(raw)) {
          skipped++;
          continue;
        }
        final record = _include(raw);
        if (record == null) continue;
        final time = _time(raw);
        if (time > (record['time'] as int)) record['time'] = time;
      }
    } else if (resource == 'folder_list') {
      void names(dynamic value, int depth) {
        if (depth > 32) return;
        if (value is List) {
          for (final item in value) {
            names(item, depth + 1);
          }
        } else if (value is Map) {
          _folderContext(value, null);
          for (final child in value.values) {
            if (child is Map || child is List) names(child, depth + 1);
          }
        }
      }

      names(data, 0);
    } else if (_isShelfResource(resource)) {
      _hasShelfSource = true;
      void visit(dynamic value, String? folder) {
        if (value is List) {
          for (final item in value) {
            visit(item, folder);
          }
        } else if (value is Map) {
          if (value.containsKey('book_type') && value['book_type'] != null) {
            if (!_novel(value) || _isDeleted(value)) {
              skipped++;
              if (_novel(value) && _isDeleted(value)) {
                final id = _id(value['book_id_str']) ?? _id(value['book_id']);
                if (id != null) {
                  _deletedShelfIds.add(id);
                  _shelfIds.remove(id);
                }
              }
              return;
            }
            // A book record's nested maps/lists are its own fields
            // (author info, nested recommendations), not more shelf
            // entries. Recursing into them would import recommendations
            // and related books as if the user had shelved them.
            final record = _include(value);
            if (record != null) {
              final id = record['id'] as String;
              if (!_deletedShelfIds.contains(id)) {
                _shelfIds.add(id);
                final bookFolder = _id(value['folder_id']) ?? folder;
                if (bookFolder != null) {
                  _bookFolders.putIfAbsent(id, () => bookFolder);
                }
              }
              final time = _time(value);
              if (time > (record['time'] as int)) record['time'] = time;
            }
            return;
          }
          final here = _folderContext(value, folder);
          for (final entry in value.entries) {
            final key = entry.key.toString().toLowerCase();
            if (key.contains('recommend') || key.contains('delete')) {
              continue;
            }
            final child = entry.value;
            if (child is Map || child is List) visit(child, here);
          }
        }
      }

      visit(data, resource == 'folder_detail' ? _id(source['folderId']) : null);
    } else if ((resource == 'progress_list' || resource == 'progress_batch') &&
        data is List) {
      for (final raw in data) {
        if (raw is! Map || !_novel(raw)) continue;
        final record = _include(raw);
        final chapter = _id(raw['item_id']);
        if (record == null || chapter == null) continue;
        final id = record['id'] as String;
        final time = _time(raw);
        final previous = _positions[id];
        if (previous != null && time < (previous['time'] as int)) continue;
        _positions[id] = {
          'time': time,
          'chapterId': chapter,
          // Preserve evidence, never reinterpret paragraph offsets as UTF-16.
          'officialAnchor': {
            for (final key in [
              'order',
              'real_chapter_order',
              'paragraph_id',
              'paragraph_offset',
              'item_progress_rate',
              'progress_rate',
            ])
              if (raw[key] is num || raw[key] is String) key: raw[key],
          },
        };
      }
    }
  }

  bool _novel(Map raw) => raw['book_type']?.toString() == '0';

  static String? _folderLabel(Map raw, {required bool folderNode}) {
    for (final key in [
      'folder_name',
      'folder_title',
      if (folderNode && !raw.containsKey('book_type')) 'name',
    ]) {
      final value = raw[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  /// Folder context for a container: its own folder id (recording the name),
  /// a bare folder name, or the enclosing folder's context.
  String? _folderContext(Map raw, String? inherited) {
    final id = _id(raw['folder_id']);
    final name = _folderLabel(raw, folderNode: id != null);
    if (id != null) {
      if (name != null) _folderNames.putIfAbsent(id, () => name);
      return id;
    }
    if (name == null) return inherited;
    if (inherited != null &&
        !inherited.startsWith('name:') &&
        !_folderNames.containsKey(inherited)) {
      _folderNames[inherited] = name;
      return inherited;
    }
    return 'name:$name';
  }

  String? _folderName(String key) {
    var name = (key.startsWith('name:') ? key.substring(5) : _folderNames[key])
        ?.trim();
    if (name == null || name.isEmpty) return null;
    if (name.length > 30) {
      var end = 30;
      final unit = name.codeUnitAt(end - 1);
      if (unit >= 0xD800 && unit <= 0xDBFF) end--;
      name = name.substring(0, end).trim();
    }
    return name.isEmpty ? null : name;
  }

  /// Shelf book id → name of the Fanqie folder it is filed in.
  Map<String, String> get shelfFolders => {
    for (final entry in _bookFolders.entries)
      if (_shelfIds.contains(entry.key)) entry.key: ?_folderName(entry.value),
  };

  Map<String, dynamic>? _include(Map raw) {
    final id = _id(raw['book_id_str']) ?? _id(raw['book_id']);
    if (id == null) return null;
    final record = _books.putIfAbsent(
      id,
      () => {
        'id': id,
        'bookId': id,
        'kind': 'book',
        'title': '',
        'cover': '',
        'author': '',
        'time': 0,
        'fanqieImported': true,
      },
    );
    _fill(record, raw);
    return record;
  }

  void _metadata(Map raw) {
    final id = _id(raw['book_id']);
    // Metadata alone is not proof of a shelf/history relationship.
    if (id == null) return;
    final record = _books[id];
    if (record != null) _fill(record, raw);
  }

  void _fill(Map<String, dynamic> record, Map raw) {
    for (final field in {
      'title': 'book_name',
      'cover': 'thumb_url',
      'author': 'author',
    }.entries) {
      final value = raw[field.value];
      if (value is String && value.isNotEmpty && value.length <= 8192) {
        if (field.key == 'cover') {
          final uri = Uri.tryParse(value);
          if (uri == null ||
              !const ['http', 'https'].contains(uri.scheme) ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty) {
            continue;
          }
        }
        record[field.key] = value;
      }
    }
  }

  Set<String> get shelfIds => Set<String>.unmodifiable(_shelfIds);

  bool get hasShelfSource => _hasShelfSource;

  bool get shelfSourceFailed => _shelfSourceFailed;

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (_shelfIds.contains(record['id'])) record,
  ];

  List<Map<String, dynamic>> get records => [
    for (final entry in _books.entries)
      {
        ...entry.value,
        if (_positions[entry.key] case final position?) ...{
          'chapterId': position['chapterId'],
          'officialAnchor': position['officialAnchor'],
          'time': (entry.value['time'] as int) > (position['time'] as int)
              ? entry.value['time']
              : position['time'],
        },
      },
  ];

  static int _time(Map raw) {
    final ms = int.tryParse('${raw['read_timestamp_ms']}') ?? 0;
    final seconds = int.tryParse('${raw['read_timestamp']}') ?? 0;
    final time = ms > 0 ? ms : seconds * 1000;
    return time >= 0 && time <= 8640000000000000 ? time : 0;
  }

  static String? _id(dynamic value) {
    final text = value?.toString() ?? '';
    return RegExp(r'^[0-9]{1,20}$').hasMatch(text) &&
            !RegExp(r'^0+$').hasMatch(text)
        ? text
        : null;
  }
}
