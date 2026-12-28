import 'platform_channel.dart';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_extras.dart';
import '../models/library_backup.dart';
import '../models/reader_marks_backup.dart';
import 'ai_reading/ai_backup.dart';
import 'ai_reading/ai_controller.dart';
import 'backup_snapshot_store.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'pending_local_marks_store.dart';
import 'portable_settings_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_underline_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';

enum AiExportStatus { notRequested, complete, compact, unavailable }

class LibraryBackupService {
  LibraryBackupService({
    AiBackupService? aiBackupService,
    ImportedBookStore? importedBookStore,
    PendingLocalMarksStore? pendingLocalMarksStore,
    BackupSnapshotStore? snapshotStore,
    this.preferencesProvider,
  }) : _aiBackupService = aiBackupService ?? AiBackupService.instance,
       _importedBookStore = importedBookStore ?? ImportedBookStore.instance,
       _pendingLocalMarksStore =
           pendingLocalMarksStore ?? PendingLocalMarksStore.instance,
       _snapshotStore = snapshotStore ?? BackupSnapshotStore.instance;
  final AiBackupService _aiBackupService;
  final ImportedBookStore _importedBookStore;
  final PendingLocalMarksStore _pendingLocalMarksStore;
  final BackupSnapshotStore _snapshotStore;
  final Future<SharedPreferences> Function()? preferencesProvider;
  static const _channel = AppMethodChannel('fqapp/library_backup');

  AiBackupRestoreResult? lastAiRestore;
  ({int bookmarks, int underlines})? lastReadingMarksRestore;
  ({int books, int marks})? lastPendingLocalMarksRestore;
  int? lastStatsRestore;
  int? lastReplacementsRestore;
  int? lastThemesRestore;
  int? lastSettingsRestore;
  BackupSnapshotMeta? lastAutoSnapshot;
  String? lastReadingMarksExportNote;
  String? lastAiExportNote;
  String? lastExtrasExportNote;
  AiExportStatus lastAiExportStatus = AiExportStatus.notRequested;

  Future<LibraryBackup> capture({
    bool includeAi = true,
    String? aiBookId,
    bool compactAi = false,
    bool includeReadingMarks = false,
    bool includeStats = false,
    bool includeReplacements = false,
    bool includeThemes = false,
    bool includeSettings = false,
  }) async {
    final library = LibraryStore.instance;
    final shelfStore = ShelfStore.instance;
    if (!library.isInitialized || !shelfStore.isReady) {
      throw StateError('本机数据尚未初始化');
    }
    final snapshot = await library.backupSnapshot();
    final shelf = shelfStore.records();
    lastReadingMarksExportNote = null;
    ReaderMarksBackup? marks;
    if (includeReadingMarks) {
      final unavailable = <String>[];
      var bookmarks = const <ReaderBookmark>[];
      var paragraphs = const <ReaderUnderline>[];
      var selections = const <ReaderRangeUnderline>[];
      try {
        bookmarks = await ReaderBookmarkStore.instance.backupSnapshot();
      } catch (error) {
        unavailable.add('书签（$error）');
      }
      try {
        final underlines = await ReaderUnderlineStore.instance.backupSnapshot();
        paragraphs = underlines.paragraphs;
        selections = underlines.selections;
      } catch (error) {
        unavailable.add('划线（$error）');
      }
      if (unavailable.isNotEmpty) {
        // Broken/unready reading-mark storage must not block exporting the
        // user's shelf and progress; report what was omitted.
        lastReadingMarksExportNote =
            '阅读标记暂不可用，本次备份未包含：${unavailable.join('、')}';
      }
      final localBookIds = <String>{
        for (final item in bookmarks)
          if (item.bookId.startsWith('local_')) item.bookId,
        for (final item in paragraphs)
          if (item.bookId.startsWith('local_')) item.bookId,
        for (final item in selections)
          if (item.bookId.startsWith('local_')) item.bookId,
      };
      final localBooks = <String, LocalBookMarksInfo>{};
      if (localBookIds.isNotEmpty) {
        final shelfTitles = <String, String>{
          for (final record in shelf)
            if (record.item.id.startsWith('local_'))
              record.item.id: record.item.title,
        };
        for (final id in localBookIds) {
          ImportedBook? imported;
          try {
            imported = await _importedBookStore.book(id);
          } catch (_) {
            // An unavailable imported-books directory must not block export.
          }
          final title = imported?.title.trim().isNotEmpty == true
              ? imported!.title
              : (shelfTitles[id] ?? '');
          localBooks[id] = LocalBookMarksInfo(
            sourceBookId: id,
            title: title,
            author: imported?.author ?? '',
            format: imported?.format ?? '',
            chapterCount: imported?.chapters.length ?? 0,
          );
        }
      }
      final candidate = ReaderMarksBackup(
        bookmarks: bookmarks,
        paragraphs: paragraphs,
        selections: selections,
        localBooks: localBooks,
      );
      if (!candidate.isEmpty) marks = candidate;
    }
    final readingMarks = marks;
    lastAiExportNote = null;
    lastAiExportStatus = AiExportStatus.notRequested;
    String? aiData;
    if (includeAi) {
      try {
        aiData = await _aiBackupService.encode(
          bookId: aiBookId,
          includeTrialDetails: !compactAi,
        );
        lastAiExportStatus = compactAi
            ? AiExportStatus.compact
            : AiExportStatus.complete;
      } on FormatException {
        rethrow;
      } catch (error) {
        // Shelf/progress backup must still work when AI storage is unavailable.
        // Report the omission in the export message.
        aiData = null;
        lastAiExportStatus = AiExportStatus.unavailable;
        lastAiExportNote = 'AI 数据暂不可用，本次备份未包含：$error';
      }
    }
    // A broken or unopened group box must not block exporting shelf/history;
    // the page tells the user this backup carries no groups (D-M9).
    final groups = ShelfGroupStore.instance.isReady
        ? ShelfGroupStore.instance.backupOrganization()
        : const <String, dynamic>{};
    ReadingStatsBackup? stats;
    if (includeStats) {
      final candidate = ReadingStatsBackup.capture(
        days: library.readTimeSnapshot(),
        kinds: library.readTimeKindSnapshot(),
      );
      if (!candidate.isEmpty) stats = candidate;
    }
    lastExtrasExportNote = null;
    final unavailableExtras = <String>[];
    TextReplacementsBackup? replacements;
    if (includeReplacements) {
      try {
        await TextReplacementStore.instance.load();
        if (TextReplacementStore.instance.loadFailed) {
          unavailableExtras.add(
            '替换规则（${TextReplacementStore.instance.warning ?? '读取失败'}）',
          );
        } else {
          final snap = TextReplacementStore.instance.snapshot;
          if (snap.rules.isNotEmpty) {
            replacements = TextReplacementsBackup(
              enabled: snap.enabled,
              rules: snap.rules,
            );
          }
        }
      } catch (error) {
        unavailableExtras.add('替换规则（$error）');
      }
    }
    ThemeBackup? themes;
    PortableSettingsBackup? settings;
    if (includeThemes || includeSettings) {
      SharedPreferences? sp;
      try {
        sp = await (preferencesProvider ?? SharedPreferences.getInstance)();
      } catch (error) {
        if (includeThemes) unavailableExtras.add('主题配置（$error）');
        if (includeSettings) unavailableExtras.add('便携设置（$error）');
      }
      if (sp != null) {
        if (includeThemes) {
          try {
            final candidate = PortableSettingsStore.captureTheme(sp);
            if (!candidate.isEmpty) themes = candidate;
          } catch (error) {
            unavailableExtras.add('主题配置（$error）');
          }
        }
        if (includeSettings) {
          try {
            final candidate = PortableSettingsStore.captureSettings(sp);
            if (!candidate.isEmpty) settings = candidate;
          } catch (error) {
            unavailableExtras.add('便携设置（$error）');
          }
        }
      }
    }
    if (unavailableExtras.isNotEmpty) {
      lastExtrasExportNote = '以下配置暂不可用，本次备份未包含：${unavailableExtras.join('、')}';
    }
    Future<({LibraryBackup backup, FormatException? sizeError})> build(
      String? data,
    ) => Isolate.run(() {
      final backup = LibraryBackup.capture(
        shelf: shelf,
        history: snapshot.history,
        watched: snapshot.watched,
        aiData: data,
        groups: groups,
        readingMarks: readingMarks,
        readingStats: stats,
        textReplacements: replacements,
        themes: themes,
        settings: settings,
      );
      try {
        backup.encode();
        return (backup: backup, sizeError: null);
      } on FormatException catch (error) {
        return (backup: backup, sizeError: error);
      }
    });

    final initial = await build(aiData);
    final sizeError = initial.sizeError;
    if (sizeError == null) return initial.backup;
    if (!includeAi || aiData == null) throw sizeError;
    if (!compactAi) {
      // Optional trial rows are the first thing to drop. Required feedback,
      // protections and prompts are never removed silently.
      final compact = await build(
        await _aiBackupService.encode(
          bookId: aiBookId,
          includeTrialDetails: false,
        ),
      );
      if (compact.sizeError == null) {
        lastAiExportStatus = AiExportStatus.compact;
        lastAiExportNote = '备份超过 16 MB，已省略试验明细；反馈、保护和提示词仍完整。';
        return compact.backup;
      }
    }
    if (readingMarks != null &&
        !readingMarks.isEmpty &&
        (await build(null)).sizeError != null) {
      throw const FormatException(
        '备份仍超过 16 MB（书签、划线或历史记录过大）。请先清理部分历史或阅读标记后重试；'
        '不会生成缺少必需分段的备份。',
      );
    }
    throw const FormatException(
      'AI 数据仍超过 16 MB。请使用「按书导出 AI 资产」，或先清理部分历史后重试；'
      '不会生成缺少必需分段的备份。',
    );
  }

  Future<Set<String>> aiBookIds() => _aiBackupService.bookIdsWithAssets();

  Future<bool> export(LibraryBackup backup) async {
    final bytes = await Isolate.run(backup.encode);
    final stamp = backup.createdAt
        .toLocal()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    return await _channel.invokeMethod<bool>('saveBackup', {
          'name': 'fanqie-oh-backup-$stamp.json',
          'bytes': bytes,
        }) ??
        false;
  }

  Future<LibraryBackup?> pick() async {
    final bytes = await _channel.invokeMethod<Uint8List>('openBackup');
    return bytes == null
        ? null
        : Isolate.run(() => LibraryBackup.decode(bytes));
  }

  Future<({int bookmarks, int underlines})?> previewReadingMarks(
    LibraryBackup backup,
  ) async {
    final marks = backup.readingMarks;
    return marks == null ? null : _mergeReadingMarks(marks, dryRun: true);
  }

  Future<({int bookmarks, int underlines})> _mergeReadingMarks(
    ReaderMarksBackup marks, {
    required bool dryRun,
  }) async {
    // local_ marks are staged for rebinding, never merged into live stores.
    bool direct(String bookId) => !bookId.startsWith('local_');
    final bookmarks0 = marks.bookmarks.where((m) => direct(m.bookId)).toList();
    final paragraphs0 = marks.paragraphs
        .where((m) => direct(m.bookId))
        .toList();
    final selections0 = marks.selections
        .where((m) => direct(m.bookId))
        .toList();
    final bookmarks = bookmarks0.isEmpty
        ? 0
        : await ReaderBookmarkStore.instance.mergeBackup(
            bookmarks0,
            dryRun: dryRun,
          );
    final underlines = paragraphs0.isEmpty && selections0.isEmpty
        ? 0
        : await ReaderUnderlineStore.instance.mergeBackup(
            paragraphs0,
            selections0,
            dryRun: dryRun,
          );
    return (bookmarks: bookmarks, underlines: underlines);
  }

  Future<({int shelf, int history, int episodes, int groups, int assignments})>
  restore(LibraryBackup backup, {bool captureSnapshot = true}) async {
    lastReadingMarksRestore = null;
    lastPendingLocalMarksRestore = null;
    lastStatsRestore = null;
    lastReplacementsRestore = null;
    lastThemesRestore = null;
    lastSettingsRestore = null;
    lastAutoSnapshot = null;
    if (!LibraryStore.instance.isInitialized || !ShelfStore.instance.isReady) {
      throw StateError('本机数据尚未初始化');
    }
    // Validate and pre-merge the AI section before touching shelf/history.
    // A malformed AI blob must not leave a half-restored bookshelf behind.
    AiBackupRestorePlan? aiPlan;
    final ai = backup.aiData;
    if (ai != null && ai.isNotEmpty) {
      await AiReadingController.instance.init();
      aiPlan = await _aiBackupService.prepareEncoded(ai);
    }
    final groupStore = ShelfGroupStore.instance;
    // A backup that carries groups cannot be restored into a store that is
    // not ready; refuse before any write so a retry stays idempotent.
    if (backup.groups.isNotEmpty && !groupStore.isReady) {
      throw StateError('本地分类尚未初始化');
    }
    final marks = backup.readingMarks;
    final directBookmarks = <ReaderBookmark>[];
    final directParagraphs = <ReaderUnderline>[];
    final directSelections = <ReaderRangeUnderline>[];
    final pendingByBook = <String, _PendingAccumulator>{};
    if (marks != null && !marks.isEmpty) {
      final existingLocalIds = <String>{};
      final localIds = <String>{
        for (final item in marks.bookmarks)
          if (item.bookId.startsWith('local_')) item.bookId,
        for (final item in marks.paragraphs)
          if (item.bookId.startsWith('local_')) item.bookId,
        for (final item in marks.selections)
          if (item.bookId.startsWith('local_')) item.bookId,
      };
      for (final id in localIds) {
        try {
          if (await _importedBookStore.book(id) != null) {
            existingLocalIds.add(id);
          }
        } catch (_) {
          // Treat unreadable local books as absent so marks go to pending.
        }
      }
      for (final item in marks.bookmarks) {
        if (item.bookId.startsWith('local_') &&
            !existingLocalIds.contains(item.bookId)) {
          pendingByBook
              .putIfAbsent(item.bookId, _PendingAccumulator.new)
              .bookmarks
              .add(item);
        } else {
          directBookmarks.add(item);
        }
      }
      for (final item in marks.paragraphs) {
        if (item.bookId.startsWith('local_') &&
            !existingLocalIds.contains(item.bookId)) {
          pendingByBook
              .putIfAbsent(item.bookId, _PendingAccumulator.new)
              .paragraphs
              .add(item);
        } else {
          directParagraphs.add(item);
        }
      }
      for (final item in marks.selections) {
        if (item.bookId.startsWith('local_') &&
            !existingLocalIds.contains(item.bookId)) {
          pendingByBook
              .putIfAbsent(item.bookId, _PendingAccumulator.new)
              .selections
              .add(item);
        } else {
          directSelections.add(item);
        }
      }
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pendingGroups = [
      for (final entry in pendingByBook.entries)
        PendingLocalBookMarks(
          sourceBookId: entry.key,
          title: marks?.localBooks[entry.key]?.title ?? '',
          author: marks?.localBooks[entry.key]?.author ?? '',
          format: marks?.localBooks[entry.key]?.format ?? '',
          chapterCount: marks?.localBooks[entry.key]?.chapterCount ?? 0,
          bookmarks: entry.value.bookmarks,
          paragraphs: entry.value.paragraphs,
          selections: entry.value.selections,
          savedAt: nowMs,
        ),
    ];

    // Preflight the mark & replacement sections before mutating local stores.
    if (directBookmarks.isNotEmpty) {
      await ReaderBookmarkStore.instance.mergeBackup(
        directBookmarks,
        dryRun: true,
      );
    }
    if (directParagraphs.isNotEmpty || directSelections.isNotEmpty) {
      await ReaderUnderlineStore.instance.mergeBackup(
        directParagraphs,
        directSelections,
        dryRun: true,
      );
    }
    if (backup.textReplacements case final replacements?) {
      await TextReplacementEngine.instance.validateRules(replacements.rules);
    }

    // Automatically capture a pre-restore rollback snapshot before first write.
    BackupSnapshotMeta? snapshot;
    if (captureSnapshot) {
      try {
        snapshot = await _snapshotStore.capture(reason: '恢复本地备份前自动快照');
        lastAutoSnapshot = snapshot;
      } catch (_) {
        // Snapshot storage unavailability in constrained/headless environments
        // must not break backup restoration itself.
      }
    }

    try {
      // Every record was validated by LibraryBackup before any write. Groups go
      // first (so assignment capacity is known), then shelf, then history; all
      // three merges only fill gaps, so retries are idempotent.
      final merge = backup.groups.isEmpty
          ? (groups: 0, assignments: 0)
          : await groupStore.mergeBackup(backup.groups);
      final shelf = await ShelfStore.instance.mergeBackup(backup.shelf);
      final library = await LibraryStore.instance.mergeBackup(
        history: backup.history,
        watched: backup.watched,
      );
      if (backup.readingStats case final stats? when !stats.isEmpty) {
        lastStatsRestore = await LibraryStore.instance.mergeReadTimeBackup(
          days: stats.days,
          kinds: stats.kinds,
        );
      }
      lastAiRestore = aiPlan == null
          ? null
          : await _aiBackupService.commit(aiPlan);
      if (marks != null && !marks.isEmpty) {
        final bookmarks = directBookmarks.isEmpty
            ? 0
            : await ReaderBookmarkStore.instance.mergeBackup(directBookmarks);
        final underlines = directParagraphs.isEmpty && directSelections.isEmpty
            ? 0
            : await ReaderUnderlineStore.instance.mergeBackup(
                directParagraphs,
                directSelections,
              );
        lastReadingMarksRestore = (
          bookmarks: bookmarks,
          underlines: underlines,
        );
        if (pendingGroups.isNotEmpty) {
          await _pendingLocalMarksStore.putAll(pendingGroups);
          lastPendingLocalMarksRestore = (
            books: pendingGroups.length,
            marks: pendingGroups.fold(
              0,
              (sum, group) => sum + group.totalMarks,
            ),
          );
        }
      }
      if (backup.textReplacements case final replacements?
          when !replacements.isEmpty) {
        lastReplacementsRestore = await TextReplacementStore.instance
            .mergeBackup(replacements);
      }
      if ((backup.themes != null && !backup.themes!.isEmpty) ||
          (backup.settings != null && !backup.settings!.isEmpty)) {
        final sp = await SharedPreferences.getInstance();
        if (backup.themes case final themes? when !themes.isEmpty) {
          lastThemesRestore = await PortableSettingsStore.applyTheme(
            sp,
            themes,
          );
        }
        if (backup.settings case final settings? when !settings.isEmpty) {
          lastSettingsRestore = await PortableSettingsStore.applySettings(
            sp,
            settings,
          );
        }
        await PortableSettingsStore.reloadAllInMemoryStores(sp);
      }
      return (
        shelf: shelf,
        history: library.history,
        episodes: library.episodes,
        groups: merge.groups,
        assignments: merge.assignments,
      );
    } catch (_) {
      // Mid-restore failure: automatically roll back to the pre-restore snapshot.
      if (snapshot != null) {
        try {
          await _snapshotStore.rollback(snapshot.id);
        } catch (_) {}
      }
      rethrow;
    }
  }
}

class _PendingAccumulator {
  final bookmarks = <ReaderBookmark>[];
  final paragraphs = <ReaderUnderline>[];
  final selections = <ReaderRangeUnderline>[];
}
