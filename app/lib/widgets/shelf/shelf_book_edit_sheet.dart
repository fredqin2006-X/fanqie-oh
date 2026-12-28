import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/media_item.dart';
import '../../models/shelf_categories.dart';
import '../../models/shelf_identity.dart';
import '../../services/imported_book_store.dart';
import '../../services/shelf_cover_store.dart';
import '../../services/shelf_group_store.dart';
import '../../services/shelf_store.dart';
import '../home/home_design.dart';
import 'shelf_cover_image.dart';
import 'shelf_design.dart';

enum ShelfQuickAction {
  pinToggle,
  editInfo,
  moveCategory,
  exportEpub,
  exportMedia,
  remove,
}

/// Per-book quick action bottom sheet (triggered from trailing `⋯` or right-click).
Future<ShelfQuickAction?> showShelfBookQuickActions(
  BuildContext context, {
  required MediaItem item,
  required bool pinned,
  String? groupName,
}) {
  return showModalBottomSheet<ShelfQuickAction>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          key: const ValueKey('shelf-book-quick-actions'),
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                [
                  if (item.author.trim().isNotEmpty) item.author.trim(),
                  if (groupName != null && groupName.isNotEmpty) groupName,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              key: const Key('shelf-quick-pin'),
              leading: Icon(pinned ? LucideIcons.pin_off : LucideIcons.pin),
              title: Text(pinned ? '取消置顶' : '置顶到书架顶部'),
              onTap: () =>
                  Navigator.pop(sheetContext, ShelfQuickAction.pinToggle),
            ),
            ListTile(
              key: const Key('shelf-quick-edit'),
              leading: const Icon(LucideIcons.pencil),
              title: const Text('编辑书籍信息'),
              subtitle: const Text('修改书名、作者、封面、标签、分组与备注'),
              onTap: () =>
                  Navigator.pop(sheetContext, ShelfQuickAction.editInfo),
            ),
            ListTile(
              key: const Key('shelf-quick-category'),
              leading: const Icon(LucideIcons.folder),
              title: const Text('移至分类'),
              onTap: () =>
                  Navigator.pop(sheetContext, ShelfQuickAction.moveCategory),
            ),
            if (item.kind == 'book' || ImportedBookStore.isLocalBookId(item.id))
              ListTile(
                key: const Key('shelf-quick-export-epub'),
                leading: const Icon(LucideIcons.hard_drive_download),
                title: const Text('导出书籍'),
                subtitle: const Text('导出为 TXT 或 EPUB，可选章节范围与保存目录'),
                onTap: () =>
                    Navigator.pop(sheetContext, ShelfQuickAction.exportEpub),
              )
            else
              ListTile(
                key: const Key('shelf-quick-export-media'),
                leading: const Icon(LucideIcons.share),
                title: const Text('导出已缓存内容'),
                onTap: () =>
                    Navigator.pop(sheetContext, ShelfQuickAction.exportMedia),
              ),
            ListTile(
              key: const Key('shelf-quick-remove'),
              leading: const Icon(
                LucideIcons.bookmark_x,
                color: ShelfTokens.deleteRed,
              ),
              title: const Text(
                '移出书架',
                style: TextStyle(color: ShelfTokens.deleteRed),
              ),
              onTap: () => Navigator.pop(sheetContext, ShelfQuickAction.remove),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}

/// Result returned when the user saves edits from [showShelfBookEditSheet].
class ShelfBookEditResult {
  const ShelfBookEditResult({
    required this.record,
    required this.groupId,
    this.pickedCoverBytes,
    this.pickedCoverExtension,
    this.coverCleared = false,
  });

  final ShelfRecord record;
  final String? groupId;
  final Uint8List? pickedCoverBytes;
  final String? pickedCoverExtension;
  final bool coverCleared;
}

/// Opens a scrollable bottom sheet to edit a bookshelf entry's metadata.
///
/// Persists edits to [ShelfStore] (and [ImportedBookStore] for local books) and
/// updates group assignment in [ShelfGroupStore] when changed. Returns `true`
/// if saved.
Future<bool> showShelfBookEditSheet(
  BuildContext context, {
  required ShelfRecord record,
  ShelfCoverStore? coverStore,
  ImportedBookStore? importedBookStore,
}) async {
  final result = await showModalBottomSheet<ShelfBookEditResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => _ShelfBookEditSheet(
      record: record,
      coverStore: coverStore ?? ShelfCoverStore.instance,
    ),
  );
  if (result == null) return false;
  var finalRecord = result.record;
  final item = finalRecord.item;
  final contentKey = ShelfIdentity.contentKeyOf(item);
  final store = importedBookStore ?? ImportedBookStore.instance;

  if (ImportedBookStore.isLocalBookId(item.id)) {
    final updatedLocal = await store.updateMetadata(
      item.id,
      title: item.title,
      author: item.author,
      coverBytes: result.pickedCoverBytes,
      coverExtension: result.pickedCoverExtension,
      clearCover: result.coverCleared,
    );
    if (updatedLocal != null &&
        (result.pickedCoverBytes != null || result.coverCleared)) {
      finalRecord = finalRecord.copyWith(
        item: _copyMediaItem(item, cover: updatedLocal.coverPath ?? ''),
      );
    }
  } else if (result.pickedCoverBytes != null &&
      result.pickedCoverExtension != null) {
    final savedPath = await (coverStore ?? ShelfCoverStore.instance)
        .saveNormalizedCover(
          contentKey: contentKey,
          bytes: result.pickedCoverBytes!,
          extension: result.pickedCoverExtension!,
        );
    finalRecord = finalRecord.copyWith(
      item: _copyMediaItem(item, cover: savedPath),
    );
  }

  await ShelfStore.instance.updateRecord(finalRecord);
  final groupStore = ShelfGroupStore.instance;
  final nextGroup = result.groupId;
  if (groupStore.isReady &&
      nextGroup != null &&
      groupStore.groupOfKey(contentKey) != nextGroup) {
    await groupStore.assignKeys([contentKey], nextGroup);
  }
  return true;
}

class _ShelfBookEditSheet extends StatefulWidget {
  const _ShelfBookEditSheet({required this.record, required this.coverStore});

  final ShelfRecord record;
  final ShelfCoverStore coverStore;

  @override
  State<_ShelfBookEditSheet> createState() => _ShelfBookEditSheetState();
}

class _ShelfBookEditSheetState extends State<_ShelfBookEditSheet> {
  late final TextEditingController _title;
  late final TextEditingController _author;
  late final TextEditingController _cover;
  late final TextEditingController _tags;
  late final TextEditingController _intro;
  late final TextEditingController _note;

  late bool _pinned;
  late String _groupId;
  Uint8List? _pickedCoverBytes;
  String? _pickedCoverExtension;
  bool _coverCleared = false;
  bool _pickingCover = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final item = widget.record.item;
    _title = TextEditingController(text: item.title);
    _author = TextEditingController(text: item.author);
    _cover = TextEditingController(text: item.cover);
    _tags = TextEditingController(text: item.categories.join('、'));
    _intro = TextEditingController(text: item.intro);
    _note = TextEditingController(text: widget.record.note);
    _pinned = widget.record.pinned;
    final key = ShelfIdentity.contentKeyOf(item);
    _groupId = ShelfGroupStore.instance.isReady
        ? ShelfGroupStore.instance.groupOfKey(key)
        : ShelfCategory.unfiled;
  }

  @override
  void dispose() {
    _title.dispose();
    _author.dispose();
    _cover.dispose();
    _tags.dispose();
    _intro.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickCover() async {
    if (_pickingCover) return;
    setState(() {
      _pickingCover = true;
      _error = null;
    });
    try {
      final picked = await widget.coverStore.pickNormalizedCover();
      if (!mounted || picked == null) return;
      setState(() {
        _pickedCoverBytes = picked.bytes;
        _pickedCoverExtension = picked.extension;
        _coverCleared = false;
        _cover.text = '本地图片（已选择）';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException ? error.message : '选取封面失败，请重试';
        });
      }
    } finally {
      if (mounted) setState(() => _pickingCover = false);
    }
  }

  void _clearCover() {
    setState(() {
      _pickedCoverBytes = null;
      _pickedCoverExtension = null;
      _coverCleared = true;
      _cover.clear();
    });
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '书名不能为空');
      return;
    }
    final author = _author.text.trim();
    final rawCover = _cover.text.trim();
    final cover = _coverCleared
        ? ''
        : (_pickedCoverBytes != null ? widget.record.item.cover : rawCover);
    final tags = _tags.text
        .split(RegExp(r'[,，、;；\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final intro = _intro.text.trim();
    final note = _note.text.trim();

    final orig = widget.record.item;
    final edited = <String>{...widget.record.editedFields};
    if (title != orig.title) edited.add('title');
    if (author != orig.author) edited.add('author');
    if (_pickedCoverBytes != null || _coverCleared || cover != orig.cover) {
      edited.add('cover');
    }
    if (intro != orig.intro) edited.add('intro');
    if (!_listEquals(tags, orig.categories)) edited.add('categories');
    if (note != widget.record.note) edited.add('note');

    final nextItem = _copyMediaItem(
      orig,
      title: title,
      author: author,
      cover: cover,
      intro: intro,
      categories: tags,
    );
    final nextPinnedAt = _pinned
        ? (widget.record.pinnedAt ?? DateTime.now().millisecondsSinceEpoch)
        : null;
    final nextRecord = ShelfRecord(
      item: nextItem,
      addedAt: widget.record.addedAt,
      pinnedAt: nextPinnedAt,
      note: note,
      editedFields: Set.unmodifiable(edited),
    );
    Navigator.pop(
      context,
      ShelfBookEditResult(
        record: nextRecord,
        groupId: ShelfGroupStore.instance.isReady ? _groupId : null,
        pickedCoverBytes: _pickedCoverBytes,
        pickedCoverExtension: _pickedCoverExtension,
        coverCleared: _coverCleared,
      ),
    );
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final groupStore = ShelfGroupStore.instance;
    final groups = groupStore.isReady
        ? groupStore.groups
        : const <String, String>{};
    final previewItem = _copyMediaItem(
      widget.record.item,
      title: _title.text.trim().isEmpty
          ? widget.record.item.title
          : _title.text.trim(),
      author: _author.text.trim(),
      cover: _coverCleared ? '' : _cover.text.trim(),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: SingleChildScrollView(
            key: const Key('shelf-book-edit-sheet'),
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '编辑书籍信息',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      key: const Key('book-edit-save'),
                      onPressed: _save,
                      child: const Text('保存'),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _error!,
                    style: const TextStyle(
                      color: ShelfTokens.deleteRed,
                      fontSize: 12.5,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 64,
                        height: 90,
                        child: _pickedCoverBytes != null
                            ? Image.memory(
                                _pickedCoverBytes!,
                                fit: BoxFit.cover,
                              )
                            : ShelfCoverImage(
                                item: previewItem,
                                width: 64,
                                height: 90,
                                radius: 8,
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              OutlinedButton.icon(
                                key: const Key('book-edit-pick-cover'),
                                onPressed: _pickingCover ? null : _pickCover,
                                icon: const Icon(LucideIcons.image, size: 15),
                                label: Text(_pickingCover ? '选取中…' : '本地封面'),
                              ),
                              TextButton(
                                key: const Key('book-edit-clear-cover'),
                                onPressed: _clearCover,
                                child: const Text('恢复默认'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            key: const Key('book-edit-cover-input'),
                            controller: _cover,
                            onChanged: (_) {
                              if (_pickedCoverBytes != null || _coverCleared) {
                                setState(() {
                                  _pickedCoverBytes = null;
                                  _pickedCoverExtension = null;
                                  _coverCleared = false;
                                });
                              } else {
                                setState(() {});
                              }
                            },
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: '封面链接或路径',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('book-edit-title-input'),
                  controller: _title,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '书名',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('book-edit-author-input'),
                  controller: _author,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '作者',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('book-edit-tags-input'),
                  controller: _tags,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '标签（用顿号或逗号分隔）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('book-edit-intro-input'),
                  controller: _intro,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '简介',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('book-edit-note-input'),
                  controller: _note,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '书架备注（可用于架内搜索）',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (groupStore.isReady) ...[
                  const SizedBox(height: 12),
                  Text(
                    '所属分组',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        key: const Key('book-edit-group-_unfiled'),
                        label: const Text('未分类'),
                        selected: _groupId == ShelfCategory.unfiled,
                        onSelected: (_) =>
                            setState(() => _groupId = ShelfCategory.unfiled),
                      ),
                      for (final entry in groups.entries)
                        ChoiceChip(
                          key: Key('book-edit-group-${entry.key}'),
                          label: Text(entry.value),
                          selected: _groupId == entry.key,
                          onSelected: (_) =>
                              setState(() => _groupId = entry.key),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                SwitchListTile(
                  key: const Key('book-edit-pin-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('置顶到书架顶部'),
                  subtitle: const Text('始终排在未置顶书籍之前，不受排序方式影响'),
                  value: _pinned,
                  onChanged: (value) => setState(() => _pinned = value),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

MediaItem _copyMediaItem(
  MediaItem source, {
  String? title,
  String? author,
  String? cover,
  String? intro,
  List<String>? categories,
}) => MediaItem(
  id: source.id,
  title: title ?? source.title,
  cover: cover ?? source.cover,
  author: author ?? source.author,
  badge: source.badge,
  ep: source.ep,
  kind: source.kind,
  source: source.source,
  intro: intro ?? source.intro,
  categories: categories ?? source.categories,
  creationStatus: source.creationStatus,
  wordNumber: source.wordNumber,
  seriesId: source.seriesId,
  episodeId: source.episodeId,
);
