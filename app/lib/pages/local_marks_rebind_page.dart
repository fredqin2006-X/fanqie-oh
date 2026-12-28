import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../services/imported_book_store.dart';
import '../services/pending_local_marks_store.dart';
import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_widgets.dart';

/// Lists local-book bookmarks and underlines restored from a backup whose
/// original `local_*` id does not exist on this device, letting the user bind
/// them onto a newly imported local TXT/EPUB book.
class LocalMarksRebindPage extends StatefulWidget {
  const LocalMarksRebindPage({
    super.key,
    this.pendingStore,
    this.importedBookStore,
    this.bookmarkStore,
    this.underlineStore,
  });

  final PendingLocalMarksStore? pendingStore;
  final ImportedBookStore? importedBookStore;
  final ReaderBookmarkStore? bookmarkStore;
  final ReaderUnderlineStore? underlineStore;

  @override
  State<LocalMarksRebindPage> createState() => _LocalMarksRebindPageState();
}

class _LocalMarksRebindPageState extends State<LocalMarksRebindPage> {
  PendingLocalMarksStore get _pendingStore =>
      widget.pendingStore ?? PendingLocalMarksStore.instance;
  ImportedBookStore get _importedStore =>
      widget.importedBookStore ?? ImportedBookStore.instance;

  List<PendingLocalBookMarks> _pending = const [];
  List<ImportedBook> _localBooks = const [];
  bool _loading = true;
  String? _error;
  String? _busyBookId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final pending = await _pendingStore.list();
      var localBooks = const <ImportedBook>[];
      try {
        localBooks = await _importedStore.books();
      } catch (_) {
        // Keep pending records manageable even if imported-books root is absent.
      }
      if (!mounted) return;
      setState(() {
        _pending = pending;
        _localBooks = localBooks;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickAndBind(PendingLocalBookMarks pending) async {
    if (_localBooks.isEmpty) {
      _snack('请先在书架导入对应的本地 TXT / EPUB 书籍');
      return;
    }
    final sorted = [..._localBooks]
      ..sort((a, b) {
        final aMatch = PendingLocalBookMarks.isLikelyMatch(pending, a) ? 0 : 1;
        final bMatch = PendingLocalBookMarks.isLikelyMatch(pending, b) ? 0 : 1;
        if (aMatch != bMatch) return aMatch.compareTo(bMatch);
        return b.addedAt.compareTo(a.addedAt);
      });

    final picked = await showModalBottomSheet<ImportedBook>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final palette = HomePalette.of(sheetContext);
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.65,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    '选择目标本地书',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text(
                    '待绑定：${pending.displayTitle}'
                    '${pending.chapterCount > 0 ? '（${pending.chapterCount} 章）' : ''}',
                    style: TextStyle(fontSize: 12.5, color: palette.muted),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: sorted.length,
                    itemBuilder: (_, index) {
                      final book = sorted[index];
                      final recommended = PendingLocalBookMarks.isLikelyMatch(
                        pending,
                        book,
                      );
                      final detail = [
                        if (book.format.isNotEmpty) book.format.toUpperCase(),
                        '${book.chapters.length} 章',
                        if (book.author.isNotEmpty) book.author,
                      ].join(' · ');
                      return ListTile(
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                book.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (recommended) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.accentText.withValues(
                                    alpha: 0.12,
                                  ),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '推荐',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.accentText,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(detail),
                        onTap: () => Navigator.of(sheetContext).pop(book),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '绑定到「${picked.title}」？',
      message:
          '将把 ${pending.bookmarks.length} 个书签、'
          '${pending.underlineCount} 条划线绑定到本机已导入的「${picked.title}」。'
          '已存在的同位置记录会保留。',
      confirmLabel: '确认绑定',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busyBookId = pending.sourceBookId);
    try {
      final result = await _pendingStore.rebindToLocalBook(
        pending.sourceBookId,
        picked,
        bookmarkStore: widget.bookmarkStore,
        underlineStore: widget.underlineStore,
      );
      if (!mounted) return;
      final skippedNote = result.skipped > 0
          ? '（跳过 ${result.skipped} 条章节不匹配记录）'
          : '';
      _snack(
        '已绑定：新增 ${result.bookmarks} 个书签、${result.underlines} 条划线$skippedNote',
      );
      await _load();
    } catch (error) {
      if (!mounted) return;
      _snack('绑定失败：$error');
    } finally {
      if (mounted) setState(() => _busyBookId = null);
    }
  }

  Future<void> _delete(PendingLocalBookMarks pending) async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除这条待绑定记录？',
      message:
          '「${pending.displayTitle}」的 ${pending.bookmarks.length} 个书签与 '
          '${pending.underlineCount} 条划线将被删除，不可恢复。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _pendingStore.delete(pending.sourceBookId);
      if (!mounted) return;
      _snack('已删除待绑定记录');
      await _load();
    } catch (error) {
      if (!mounted) return;
      _snack('删除失败：$error');
    }
  }

  Future<void> _deleteAll() async {
    if (_pending.isEmpty) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '清空全部待绑定记录？',
      message: '共 ${_pending.length} 本本地书的待绑定标记，删除后不可恢复。',
      confirmLabel: '全部删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _pendingStore.clear();
      if (!mounted) return;
      _snack('已清空待绑定记录');
      await _load();
    } catch (error) {
      if (!mounted) return;
      _snack('删除失败：$error');
    }
  }

  String _subtitle(PendingLocalBookMarks item) {
    final parts = <String>[
      '${item.bookmarks.length} 个书签 · ${item.underlineCount} 条划线',
      if (item.format.isNotEmpty) item.format.toUpperCase(),
      if (item.chapterCount > 0) '${item.chapterCount} 章',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SettingsScaffold(
      title: '本地书待绑定标记',
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '待绑定记录读取失败',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: palette.muted),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_pending.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: SettingsGroupCard(
                      children: [
                        SettingsRow(
                          icon: LucideIcons.circle_check,
                          title: '没有待绑定的本地书标记',
                          subtitle: '恢复包含本地电子书的备份后，未匹配的书签和划线会出现在这里。',
                        ),
                      ],
                    ),
                  )
                else ...[
                  if (_localBooks.isEmpty) ...[
                    SettingsGroupCard(
                      children: [
                        SettingsRow(
                          icon: LucideIcons.info,
                          title: '本机尚未导入本地电子书',
                          subtitle: '请先在书架导入对应的 TXT / EPUB 文件，再回到这里绑定。',
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  const SettingsSectionHeader(title: '待绑定本地书'),
                  const SizedBox(height: 8),
                  SettingsGroupCard(
                    children: [
                      for (final item in _pending)
                        SettingsRow(
                          key: ValueKey(
                            'local-marks-pending-${item.sourceBookId}',
                          ),
                          icon: LucideIcons.bookmark,
                          title: item.displayTitle,
                          subtitle: _subtitle(item),
                          trailing: _busyBookId == item.sourceBookId
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextButton(
                                      key: ValueKey(
                                        'local-marks-bind-${item.sourceBookId}',
                                      ),
                                      onPressed: _localBooks.isEmpty
                                          ? null
                                          : () => _pickAndBind(item),
                                      child: const Text('绑定'),
                                    ),
                                    IconButton(
                                      tooltip: '删除待绑定记录',
                                      icon: Icon(
                                        LucideIcons.trash,
                                        size: 18,
                                        color: palette.muted,
                                      ),
                                      onPressed: () => _delete(item),
                                    ),
                                  ],
                                ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: _deleteAll,
                    child: const Text('清空全部待绑定记录'),
                  ),
                ],
              ],
            ),
    );
  }
}
