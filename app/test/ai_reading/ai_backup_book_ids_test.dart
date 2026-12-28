import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/services/ai_reading/ai_backup.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/app_theme.dart';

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
    for (final boxName in [AiStore.feedbackBoxName]) {
      await Hive.box<dynamic>(boxName).clear();
    }
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  test('per-book export lists a book carrying only its own prompt', () async {
    await settings.setBehaviorPrompt('prompt-only-book', '只改这本书');

    final ids = await AiBackupService.instance.bookIdsWithAssets();
    expect(ids, {'prompt-only-book'});

    final payload = await AiBackupService.instance.capture(
      bookId: 'prompt-only-book',
    );
    expect(payload.bookPrompts, {'prompt-only-book': '只改这本书'});
  });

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
        'books': {'empty-book': '', 'online-empty': '  '},
      },
    });
    await AiBackupService.instance.restore(legacy);
    expect(settings.bookOverrides('empty-book'), isEmpty);
    expect(settings.bookOverrides('online-empty'), isEmpty);
  });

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

  testWidgets('export labels explain assets from books outside the shelf', (
    tester,
  ) async {
    await tester.runAsync(
      () => settings.setBehaviorPrompt('offline-deleted', '保留旧书资产'),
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
    expect(find.text('未在书架中的书籍（offline-deleted）'), findsOneWidget);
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
