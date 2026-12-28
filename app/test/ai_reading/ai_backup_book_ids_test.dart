import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/ai_reading/settings/ai_local_rebind_page.dart';
import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/ai_reading/ai_backup.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/ai_reading/ai_prompt_service.dart';
import 'package:fqapp/services/imported_book_store.dart';

import '../support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final settings = AiSettingsStore.instance;

  setUpAll(() async {
    mockSecureKeyStorage();
    directory = await Directory.systemTemp.createTemp('ai-book-export-');
    Hive.init(directory.path);
    await settings.init();
    await AiStore.instance.init();
    expect(settings.isAvailable, isTrue, reason: settings.status);
    expect(
      AiStore.instance.isAvailable,
      isTrue,
      reason: AiStore.instance.status,
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    for (final id in settings.allBookOverrides.keys.toList()) {
      await settings.clearBookOverrides(id);
    }
    for (final boxName in [AiStore.pendingBoxName, AiStore.feedbackBoxName]) {
      await Hive.box<dynamic>(boxName).clear();
    }
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  test('per-book export lists a book carrying only its own prompt', () async {
    await settings.setBehaviorPrompt('prompt-only-book', '只改这本书');
    await settings.setBookOverride(
      'display-only-book',
      'displayMode',
      'overlay',
    );

    final ids = await AiBackupService.instance.bookIdsWithAssets();

    expect(ids, {'prompt-only-book'});
    final payload = await AiBackupService.instance.capture(
      bookId: 'prompt-only-book',
    );
    expect(payload.bookPrompts, {'prompt-only-book': '只改这本书'});
  });

  test(
    'per-book export lists a book carrying only a pending binding',
    () async {
      final aggregate = AiFeedbackAggregate(
        bookId: 'pending-only-book',
        chapterId: 'pending-chapter',
        canonicalVersion: 1,
        canonicalHash: '0123456789abcdef',
        aggregateRevision: 1,
        cases: const [],
        protections: const [],
        updatedAt: DateTime(2026, 11, 30),
      );
      await AiStore.instance.putPending(
        AiPendingBinding(
          id: 'pending-only-binding',
          sourceBookId: 'pending-only-book',
          sourceChapterId: 'pending-chapter',
          title: 'pending chapter',
          canonicalHash: '0123456789abcdef',
          canonicalVersion: 1,
          aggregate: aggregate,
          createdAt: DateTime(2026, 11, 30),
        ),
      );

      final ids = await AiBackupService.instance.bookIdsWithAssets();
      expect(ids, {'pending-only-book'});

      final payload = await AiBackupService.instance.capture(
        bookId: 'pending-only-book',
      );
      expect(payload.pending, hasLength(1));
      expect(payload.pending.single.id, 'pending-only-binding');
    },
  );

  test('empty and whitespace book prompts are not exportable assets', () async {
    await settings.setBehaviorPrompt('empty-prompt', '');
    await settings.setBehaviorPrompt('blank-prompt', ' \n\t ');
    expect(await AiBackupService.instance.bookIdsWithAssets(), isEmpty);
    expect((await AiBackupService.instance.capture()).bookPrompts, isEmpty);

    final legacy = AiBackupPayload.fromJson({
      'format': 'fqapp.ai-backup',
      'version': 1,
      'feedback': [],
      'prompts': [],
      'candidates': [],
      'promptState': {
        'books': {'local_empty': '', 'online_empty': '  '},
      },
    });
    await AiBackupService.instance.restore(legacy);
    expect(settings.bookOverrides('local_empty'), isEmpty);
    expect(settings.bookOverrides('online_empty'), isEmpty);
    expect(await AiStore.instance.pendingBindings(), isEmpty);
  });

  test(
    'local book prompt survives export and reimport with a new id',
    () async {
      final imports = ImportedBookStore(
        rootDirectoryProvider: () async => Directory('${directory.path}/books'),
      );
      final bytes = utf8.encode('第一章 重逢\n这是需要校对的同一本书。');
      final original = await imports.importBytes(
        fileName: '书.txt',
        bytes: bytes,
      );
      final service = AiBackupService.instance;
      const prompt = '保留人物姓名，只修正同音错字。';
      await settings.setBehaviorPrompt(original.id, prompt);
      expect(await service.bookIdsWithAssets(), {original.id});
      final encoded = await service.encode(bookId: original.id);
      await settings.clearBookOverrides(original.id);

      final imported = await imports.importBytes(
        fileName: '书.txt',
        bytes: bytes,
      );
      expect(imported.id, isNot(original.id));
      final result = await service.decodeAndRestore(encoded);
      expect(result.pending, 1);
      expect(settings.bookOverrides(original.id), isEmpty);
      expect(settings.bookOverrides(imported.id), isEmpty);

      // A second backup must keep a prompt that has not been bound yet.
      final pendingExport = await service.encode(bookId: original.id);
      for (final binding in await AiStore.instance.pendingBindings()) {
        await AiStore.instance.deletePending(binding.id);
      }
      await service.decodeAndRestore(pendingExport);
      final binding = (await AiStore.instance.pendingBindings()).single;
      expect(binding.aggregate, isNull);
      expect(binding.behaviorPrompt, prompt);
      expect(await service.bookIdsWithAssets(), {original.id});

      await settings.setBehaviorPrompt(imported.id, '本机已有提示词');
      await expectLater(
        service.bindBookPrompt(binding, imported.id),
        throwsA(isA<StateError>()),
      );
      expect(settings.resolvedPrompt(imported.id).text, '本机已有提示词');
      expect(await AiStore.instance.pendingBindings(), hasLength(1));
      await settings.clearBookOverrides(imported.id);

      await service.bindBookPrompt(binding, imported.id);
      expect(await AiStore.instance.pendingBindings(), isEmpty);
      expect(settings.resolvedPrompt(imported.id).text, prompt);
      expect(
        await AiPromptService.instance.previewSystemPrompt(imported.id),
        contains(prompt),
      );
      expect(await service.bookIdsWithAssets(), {imported.id});
      expect((await service.capture(bookId: imported.id)).bookPrompts, {
        imported.id: prompt,
      });
    },
  );

  test('unavailable storage reports the same cause as capture', () async {
    final service = AiBackupService(store: _UnavailableStore());
    final unavailable = throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        'AI 数据箱不可用：密钥环已锁定',
      ),
    );
    await expectLater(service.bookIdsWithAssets(), unavailable);
    await expectLater(service.capture(), unavailable);
  });

  testWidgets('restored prompt can be bound from the new local book page', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => '${directory.path}/ui-books',
    );
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final imported = await tester.runAsync(() async {
      await settings.setBehaviorPrompt('local_previous', '保留专有名词');
      final encoded = await AiBackupService.instance.encode(
        bookId: 'local_previous',
      );
      await settings.clearBookOverrides('local_previous');
      await AiBackupService.instance.decodeAndRestore(encoded);
      return ImportedBookStore.instance.importBytes(
        fileName: '新导入的书.txt',
        bytes: utf8.encode('第一章 重逢\n原书正文。'),
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: AiLocalRebindPage(bookId: imported!.id, title: imported.title),
      ),
    );
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(finder, findsOneWidget);
    }

    await waitFor(find.text('绑定'));
    await tester.runAsync(() => tester.tap(find.text('绑定')));
    await tester.pumpAndSettle();
    expect(find.textContaining('保留专有名词'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.text('确认绑定')));
    await waitFor(find.text('没有待处理记录'));
    expect(settings.resolvedPrompt(imported.id).text, '保留专有名词');
    expect(settings.bookOverrides('local_previous'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export labels explain assets from books outside the shelf', (
    tester,
  ) async {
    await tester.runAsync(
      () => settings.setBehaviorPrompt('local_deleted', '保留旧书资产'),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const LibraryBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('按书导出 AI 资产'));
    await tester.tap(find.text('按书导出 AI 资产'));
    await tester.pumpAndSettle();
    expect(find.text('未在书架中的书籍（local_deleted）'), findsOneWidget);
  });
}

class _UnavailableStore implements AiStore {
  @override
  bool get isAvailable => false;

  @override
  String get status => 'AI 数据箱不可用：密钥环已锁定';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
