import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/ai_reading/ai_budget.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_reader_comments.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

import '../support/secure_key_storage_mock.dart';

/// One streamed assistant answer, in the wire format the client reads.
String _sse(String content) {
  final buffer = StringBuffer();
  void event(Map<String, dynamic> value) =>
      buffer.write('data: ${jsonEncode(value)}\n\n');
  event({
    'choices': [
      {
        'delta': {'content': content},
      },
    ],
  });
  event({
    'choices': [
      {'delta': {}, 'finish_reason': 'stop'},
    ],
    'usage': {'prompt_tokens': 12, 'completion_tokens': 3, 'total_tokens': 15},
  });
  buffer.write('data: [DONE]\n\n');
  return buffer.toString();
}

AiFormalCacheEntry _seedFormal({
  required String bookId,
  required AiChapterSnapshot snapshot,
}) {
  return AiFormalCacheEntry(
    bookId: bookId,
    canonicalHash: snapshot.canonicalHash,
    canonicalVersion: snapshot.canonicalVersion,
    activeRunId: 'run-seed-$bookId',
    edits: const [],
    status: 'success_empty',
    generation: 1,
    updatedAt: DateTime(2026),
    sourceUtf16Length: snapshot.sourceUtf16Length,
    paragraphBoundaryFingerprint: snapshot.paragraphBoundaryFingerprint,
    integrityHash: aiIntegrityHash(jsonEncode(const <Object>[])),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  // 在 setUpAll 里进入 test zone 后才取单例：AiReadingController 构造链会创建
  // http.Client，在 main 顶层求值会因缺少测试 binding 的 zone 而加载失败。
  late final AiSettingsStore settings;
  late final AiStore store;
  late final AiReadingController controller;

  setUpAll(() async {
    mockSecureKeyStorage();
    directory = await Directory.systemTemp.createTemp('ai-request-gates-');
    Hive.init(directory.path);
    settings = AiSettingsStore.instance;
    store = AiStore.instance;
    controller = AiReadingController.instance;
    await controller.init();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'fixture',
        label: 'Fixture',
        baseUrl: 'https://fixture.invalid/v1',
        credentialRef: 'fixture-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await AiCredentialStore.instance.write('fixture-key', 'test-key');
  });

  tearDownAll(() async {
    await Hive.close().timeout(const Duration(seconds: 5));
    await directory.delete(recursive: true);
  });

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/ai_request'),
          (call) async => call.method == 'acquire' ? 'fixture-lease' : null,
        );
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );
  });

  ChapterContent content() =>
      ChapterContent(blocks: const [ChapterParagraph('他推开门，屋里静得可怕。')]);

  Future<int> prefetch({
    required String bookId,
    required String chapterId,
    required ChapterContent nextContent,
    double progress = 1.0,
  }) async {
    var loads = 0;
    await controller.maybePrefetch(
      bookId: bookId,
      nextChapterId: chapterId,
      nextChapterTitle: '',
      nextContent: nextContent,
      chapterProgress: progress,
      commentsLoader: () async {
        loads++;
        return const <AiReaderComment>[];
      },
    );
    return loads;
  }

  test('预取门槛不通过时不拉评论', () async {
    final chapter = content();

    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: false,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );
    expect(
      await prefetch(bookId: 'gate-off', chapterId: 'c', nextContent: chapter),
      0,
    );
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );

    await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
    expect(
      await prefetch(
        bookId: 'gate-no-consent',
        chapterId: 'c',
        nextContent: chapter,
      ),
      0,
    );

    await settings.saveDevice(
      const AiDeviceSettings(cloudConsent: true, cloudConsentVersion: 1),
    );
    expect(
      await prefetch(
        bookId: 'gate-legacy-consent',
        chapterId: 'c',
        nextContent: chapter,
      ),
      0,
    );

    await settings.saveDevice(
      const AiDeviceSettings(cloudConsent: true, deviceDisabled: true),
    );
    expect(
      await prefetch(
        bookId: 'gate-device-off',
        chapterId: 'c',
        nextContent: chapter,
      ),
      0,
    );

    // 进度低于阈值时反复滚动也不发评论请求。
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    var loads = 0;
    for (var i = 0; i < 5; i++) {
      loads += await prefetch(
        bookId: 'gate-low-progress',
        chapterId: 'c',
        nextContent: chapter,
        progress: 0.2,
      );
    }
    expect(loads, 0);
    expect(controller.statusFor('gate-low-progress', 'c').running, isFalse);
  });

  test('预取命中正式缓存时只写状态不拉评论', () async {
    final chapter = content();
    final snapshot = AiChapterSnapshotBuilder.fromContent(chapter, '');
    const bookId = 'gate-prefetch-cached';
    const chapterId = 'c';
    expect(
      await store.putFormal(_seedFormal(bookId: bookId, snapshot: snapshot)),
      isTrue,
    );

    expect(
      await prefetch(
        bookId: bookId,
        chapterId: chapterId,
        nextContent: chapter,
      ),
      0,
    );
    expect(controller.statusFor(bookId, chapterId).success, isTrue);
  });

  test('requestChapter 门槛不通过时不拉评论', () async {
    final chapter = content();

    Future<int> request(String bookId) async {
      var loads = 0;
      final result = await controller.requestChapter(
        bookId: bookId,
        chapterId: 'c',
        chapterTitle: '',
        content: chapter,
        commentsLoader: () async {
          loads++;
          return const <AiReaderComment>[];
        },
      );
      expect(result, isNull);
      return loads;
    }

    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: false,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );
    expect(await request('gate-req-off'), 0);
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        providerId: 'fixture',
        modelId: 'fixture-model',
      ),
    );

    await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
    expect(await request('gate-req-no-consent'), 0);

    await settings.saveDevice(
      const AiDeviceSettings(cloudConsent: true, cloudConsentVersion: 1),
    );
    expect(await request('gate-req-legacy-consent'), 0);

    await settings.saveDevice(
      const AiDeviceSettings(cloudConsent: true, deviceDisabled: true),
    );
    expect(await request('gate-req-device-off'), 0);
  });

  test('requestChapter 命中正式缓存时不拉评论', () async {
    final chapter = content();
    final snapshot = AiChapterSnapshotBuilder.fromContent(chapter, '');
    const bookId = 'gate-req-cached';
    const chapterId = 'c';
    expect(
      await store.putFormal(_seedFormal(bookId: bookId, snapshot: snapshot)),
      isTrue,
    );

    var loads = 0;
    final result = await controller.requestChapter(
      bookId: bookId,
      chapterId: chapterId,
      chapterTitle: '',
      content: chapter,
      commentsLoader: () async {
        loads++;
        return const <AiReaderComment>[];
      },
    );
    expect(result, isNotNull);
    expect(result!.fromCache, isTrue);
    expect(loads, 0);
  });

  test('coordinator 只在正式缓存未命中且真要发请求时调用评论加载', () async {
    final requests = <Map<String, dynamic>>[];
    final transport = MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response.bytes(
        utf8.encode(_sse('{"edits":[]}')),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    addTearDown(transport.close);
    final coordinator = AiCoordinator(
      client: AiChatCompletionsClient(client: transport),
    );
    final chapter = content();
    var loads = 0;
    Future<List<AiReaderComment>> loadComments() async {
      loads++;
      return const [AiReaderComment(paragraphIndex: 0, comment: '这里是不是写错了？')];
    }

    final first = await coordinator.runFormal(
      bookId: 'gate-coordinator',
      chapterId: 'c',
      chapterTitle: '',
      content: chapter,
      commentsLoader: loadComments,
    );
    expect(first.ok, isTrue);
    expect(first.fromCache, isFalse);
    expect(loads, 1);
    expect(requests, hasLength(1));

    final cached = await coordinator.runFormal(
      bookId: 'gate-coordinator',
      chapterId: 'c',
      chapterTitle: '',
      content: chapter,
      commentsLoader: loadComments,
    );
    expect(cached.ok, isTrue);
    expect(cached.fromCache, isTrue);
    expect(loads, 1);
    expect(requests, hasLength(1));

    final refreshed = await coordinator.runFormal(
      bookId: 'gate-coordinator',
      chapterId: 'c',
      chapterTitle: '',
      content: chapter,
      forceRefresh: true,
      commentsLoader: loadComments,
    );
    expect(refreshed.ok, isTrue);
    expect(refreshed.fromCache, isFalse);
    expect(loads, 2);
    expect(requests, hasLength(2));
  });

  test('requestChapter 预算门拦截时不调用评论加载器', () async {
    final chapter = content();
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        providerId: 'fixture',
        modelId: 'fixture-model',
        dailyRequestLimit: 1,
      ),
    );
    // 写入今日全局投影，让下一次请求触达每日请求上限。
    await store.putProjection(
      AiBudgetProjection(
        bucketDay: AiBudgetService.dayKey(),
        bookId: null,
        requestCount: 1,
        taskCount: 1,
        tokenSum: 0,
        unknownUsageCount: 0,
        costMicros: 0,
        currency: 'CNY',
        updatedAt: DateTime.now(),
      ),
    );

    var loads = 0;
    final result = await controller.requestChapter(
      bookId: 'gate-req-budget',
      chapterId: 'c',
      chapterTitle: '',
      content: chapter,
      commentsLoader: () async {
        loads++;
        return const <AiReaderComment>[];
      },
    );
    expect(result, isNotNull);
    expect(result!.needsBudgetConfirmation, isTrue);
    expect(result.errorCodes, contains('BUDGET_CONFIRM'));
    expect(loads, 0);
  });

  test('commentsLoader 抛错时按没有留言继续请求', () async {
    final requests = <Map<String, dynamic>>[];
    final transport = MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response.bytes(
        utf8.encode(_sse('{"edits":[]}')),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    addTearDown(transport.close);
    final coordinator = AiCoordinator(
      client: AiChatCompletionsClient(client: transport),
    );
    final chapter = content();
    var loads = 0;
    final result = await coordinator.runFormal(
      bookId: 'gate-coordinator-loader-error',
      chapterId: 'c',
      chapterTitle: '',
      content: chapter,
      commentsLoader: () async {
        loads++;
        throw StateError('段评接口超时');
      },
    );
    expect(result.ok, isTrue);
    expect(loads, 1);
    expect(requests, hasLength(1));
    final messages = requests.single['messages'] as List<dynamic>;
    final system =
        messages.cast<Map<String, dynamic>>().firstWhere(
              (m) => m['role'] == 'system',
            )['content']
            as String;
    expect(system, isNot(contains('以下是读者对这一章的留言：')));
  });
}
