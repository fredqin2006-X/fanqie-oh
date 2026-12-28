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

const _corruptingEdit =
    '{"edits":[{"original":"113魂力","replacement":"113分魂力",'
    '"category":"术语","reason":"看起来更顺"}]}';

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
    directory = await Directory.systemTemp.createTemp('ai-term-guard-');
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

  test('a corrupting edit never reaches the reader', () async {
    final requests = <Map<String, dynamic>>[];
    final transport = MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      final content = requests.length == 1 ? _corruptingEdit : '{"edits":[]}';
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
      bookId: 'guard-book',
      chapterId: 'guard-chapter',
      chapterTitle: '',
      content: ChapterContent(blocks: [const ChapterParagraph('他凝聚了113魂力。')]),
    );

    // The corrupting edit is rejected, the repair turn explains why, and the
    // chapter keeps the original text.
    expect(result.ok, isTrue);
    expect(result.formal?.edits, isEmpty);
    expect(requests, hasLength(2));
    final messages = requests.last['messages'] as List;
    final repair = messages.last as Map<String, dynamic>;
    expect(repair['content'], contains('TERM_DIGIT_MUTATED'));
    expect(repair['content'], contains('放弃这些修改项'));
  });
}
