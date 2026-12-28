import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final settings = AiSettingsStore.instance;

  setUpAll(() async {
    mockSecureKeyStorage();
    directory = await Directory.systemTemp.createTemp('ai-repeat-run-');
    Hive.init(directory.path);
    await AiReadingController.instance.init();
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

  test('重复位置会写进请求，模型造出的新重复句会被挡下', () async {
    final requests = <Map<String, dynamic>>[];
    final transport = MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      final content = requests.length == 1
          ? '{"edits":[{"original":"他又升了一级。",'
                '"replacement":"他经过三年的苦修终于升到了第十五级。",'
                '"category":"重复表达","reason":"测试"}]}'
          : '{"edits":[]}';
      return http.Response.bytes(
        utf8.encode(_sse(content)),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });
    addTearDown(transport.close);

    final coordinator = AiCoordinator(
      client: AiChatCompletionsClient(client: transport),
    );
    final result = await coordinator.runFormal(
      bookId: 'repeat-book',
      chapterId: 'repeat-chapter',
      chapterTitle: '',
      content: ChapterContent(
        blocks: [
          const ChapterParagraph('他经过三年的苦修终于升到了第十五级。'),
          const ChapterParagraph('于是他经过三年的苦修终于升到了第十五级。'),
          const ChapterParagraph('他又升了一级。'),
        ],
      ),
    );

    // 第一次请求带着本地比对出来的重复位置。
    final system =
        (requests.first['messages'] as List).first as Map<String, dynamic>;
    expect((system['content'] as String), contains('【重复检测】'));

    // 模型写出新的重复句后进入修复轮，修复轮里说明了原因。
    expect(requests, hasLength(2));
    final repair =
        (requests.last['messages'] as List).last as Map<String, dynamic>;
    expect(repair['content'], contains('REPEAT_EDIT_CREATED'));

    // 修复轮之后没有重复句，正文保持原样。
    expect(result.ok, isTrue);
    expect(result.formal?.edits, isEmpty);
  });
}
