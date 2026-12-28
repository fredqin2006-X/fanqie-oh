import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_comment_hints.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/ai_reading/ai_coordinator.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_prompt.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

import '../support/secure_key_storage_mock.dart';

const String _body = '他推开门，屋里静得可怕。';

/// 一条段评正文（上游真实形状）。
Map<String, dynamic> _comment({
  required String id,
  required String text,
  required String userId,
  bool isAuthorTag = false,
  bool hidden = false,
}) => {
  'comment': {
    'comment_id': id,
    'common': {
      'content': {'text': text},
      'user_info': {
        'base_info': {'user_name': '读者', 'user_id': userId},
        'user_tag': {'is_author': isAuthorTag},
      },
      // 官方 permission_executed_by：管理员隐藏过的评论正文可能仍随接口返回。
      'permission_executed_by': hidden ? 1 : 0,
    },
    'stat': {'digg_count': 0},
  },
  'stat': {'digg_count': 0},
};

/// 假后端：章节段评清单 + 段落评论正文。
class _FakeBackend {
  _FakeBackend({required this.comments});

  final List<Map<String, dynamic>> comments;

  late final http.Client client = MockClient((request) async {
    final path = request.url.path;
    if (path.startsWith('/api/v1/chapters/')) {
      return _json({
        'code': 0,
        'data': {
          'item_version': 'v1',
          'data': {
            '0': {'count': comments.length, 'user_count': comments.length},
          },
        },
      });
    }
    return _json({
      'code': 0,
      'data': {
        'common_list_info': {'total': comments.length},
        'data_list': comments,
      },
    });
  });

  ApiClient get api =>
      ApiClient(client: client, baseUrl: 'http://localhost:9000');

  static http.Response _json(Map<String, dynamic> payload) =>
      http.Response.bytes(utf8.encode(jsonEncode(payload)), 200);
}

/// 一条流式回复，形状与模型服务一致。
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
    directory = await Directory.systemTemp.createTemp('ai-comment-privacy-');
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

  Future<List<AiReaderComment>> loadComments(
    _FakeBackend backend, {
    String bookAuthorId = '',
  }) async {
    final quotes = await loadAiChapterComments(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      itemVersion: 'v1',
    );
    return buildAiReaderComments(
      paragraphs: const [_body],
      quotes: quotes,
      bookAuthorId: bookAuthorId,
    );
  }

  test('管理员隐藏的段评不进面板候选', () async {
    final backend = _FakeBackend(
      comments: [
        _comment(id: 'c-normal', text: '他推开门，这里是不是写错了？', userId: '123'),
        _comment(
          id: 'c-hidden',
          text: '屋里静得可怕，被管理员隐藏的正文',
          userId: '456',
          hidden: true,
        ),
      ],
    );
    addTearDown(backend.client.close);

    final quotes = await loadAiChapterComments(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      itemVersion: 'v1',
    );
    expect(quotes, hasLength(1));
    expect(quotes.single.text, '他推开门，这里是不是写错了？');

    final hints = extractAiCommentHints(
      paragraphs: const [_body],
      comments: quotes,
    );
    expect(hints, hasLength(1));
    expect(hints.single.comment, '他推开门，这里是不是写错了？');
    expect(hints.single.comment, isNot(contains('被管理员隐藏')));
  });

  test('管理员隐藏的段评不进模型请求', () async {
    final backend = _FakeBackend(
      comments: [
        _comment(id: 'c-normal', text: '他推开门，这里是不是写错了？', userId: '123'),
        _comment(
          id: 'c-hidden',
          text: '屋里静得可怕，被管理员隐藏的正文',
          userId: '456',
          hidden: true,
        ),
      ],
    );
    addTearDown(backend.client.close);

    final comments = await loadComments(backend);
    expect(comments, hasLength(1));
    expect(comments.single.comment, isNot(contains('被管理员隐藏')));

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
    await coordinator.runFormal(
      bookId: 'privacy-book',
      chapterId: 'privacy-chapter',
      chapterTitle: '',
      content: ChapterContent(blocks: [const ChapterParagraph(_body)]),
      comments: comments,
      forceRefresh: true,
    );

    expect(requests, isNotEmpty);
    final system =
        (requests.first['messages'] as List).first as Map<String, dynamic>;
    final content = system['content'] as String;
    expect(content, contains('他推开门，这里是不是写错了？'));
    expect(content, isNot(contains('被管理员隐藏')));
  });

  test('只有本书作者账号才标成作者', () async {
    final backend = _FakeBackend(
      comments: [
        // 上游 is_author 标志为 false，但账号就是本书作者（官方带 2_ 前缀）。
        _comment(
          id: 'c-author',
          text: '他推开门，这里是不是写错了？',
          userId: '123',
          isAuthorTag: false,
        ),
        // 上游 is_author 标志为 true，但那是别的书的作者。
        _comment(
          id: 'c-other-author',
          text: '屋里静得可怕，这里也不太对',
          userId: '456',
          isAuthorTag: true,
        ),
      ],
    );
    addTearDown(backend.client.close);

    final comments = await loadComments(backend, bookAuthorId: '2_123');
    expect(comments, hasLength(2));
    final byComment = {
      for (final comment in comments) comment.comment: comment,
    };
    expect(
      byComment['他推开门，这里是不是写错了？']!.isAuthor,
      isTrue,
      reason: '账号与本书作者一致，即使上游没打作者标志',
    );
    expect(
      byComment['屋里静得可怕，这里也不太对']!.isAuthor,
      isFalse,
      reason: '上游标志为 true 但账号不是本书作者',
    );

    final segment = aiBuildReaderCommentPrompt(comments);
    expect(segment, contains('（作者）'));
  });

  test('拿不到本书作者账号时不标注作者', () async {
    final backend = _FakeBackend(
      comments: [
        _comment(
          id: 'c-author',
          text: '他推开门，这里是不是写错了？',
          userId: '123',
          isAuthorTag: true,
        ),
      ],
    );
    addTearDown(backend.client.close);

    final comments = await loadComments(backend);
    expect(comments, hasLength(1));
    expect(comments.single.isAuthor, isFalse);
    expect(aiBuildReaderCommentPrompt(comments), isNot(contains('（作者）')));
  });
}
