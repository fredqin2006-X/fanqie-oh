import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fakeMp3 = Uint8List.fromList([
    0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, // ID3v2 header
    0xff, 0xfb, 0x90, 0x00,
  ]);

  group('LegadoHttpTtsRule', () {
    test('parses single rule and Legado array JSON with POST options', () {
      final json = jsonEncode([
        {
          'id': 'rule-a',
          'name': '示例朗读',
          'url':
              'https://tts.example.com/speak,{"method":"POST","body":"text={{java.encodeURI(speakText)}}&speed={{speakSpeed}}","headers":{"X-Voice":"zh"}}',
          'contentType': 'application/x-www-form-urlencoded',
        },
      ]);
      final rules = LegadoHttpTtsRule.importJson(json);
      expect(rules, hasLength(1));
      final rule = rules.single;
      expect(rule.id, 'rule-a');
      expect(rule.name, '示例朗读');
      expect(rule.allowLocalTarget, isFalse);

      final template = rule.validate();
      expect(template.method, 'POST');
      expect(template.headers['X-Voice'], 'zh');
      expect(
        LegadoHttpTtsRule.expandTemplate(
          template.body!,
          text: '你好 世界',
          rate: 1.0,
        ),
        contains(Uri.encodeComponent('你好 世界')),
      );
    });

    test(
      'rejects arbitrary JS expressions, host injection, and forbidden headers',
      () {
        expect(
          () => LegadoHttpTtsRule.fromJson({
            'name': 'js',
            'url': 'https://tts.example.com/s?t={{java.ajax("http://x")}}',
          }),
          throwsFormatException,
        );
        expect(
          () => LegadoHttpTtsRule.fromJson({
            'name': 'host-inject',
            'url': 'https://{{speakText}}.example.com/s',
          }),
          throwsFormatException,
        );
        expect(
          () => LegadoHttpTtsRule.fromJson({
            'name': 'bad-header',
            'url':
                'https://tts.example.com/s,{"headers":{"Host":"evil.local"}}',
          }),
          throwsFormatException,
        );
        expect(
          () => LegadoHttpTtsRule.fromJson({
            'name': 'bad-scheme',
            'url': 'file:///etc/passwd',
          }),
          throwsFormatException,
        );
      },
    );
  });

  group('LegadoHttpTtsSynthesizer (real local HttpServer)', () {
    late HttpServer server;
    HttpOverrides? previousHttpOverrides;

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = previousHttpOverrides;
    });

    test(
      'blocks loopback by default and succeeds when allowLocalTarget=true',
      () async {
        server.listen((req) async {
          req.response.headers.set('content-type', 'audio/mpeg');
          req.response.add(fakeMp3);
          await req.response.close();
        });

        final blockedRule = LegadoHttpTtsRule(
          id: 'local-blocked',
          name: '本地阻断',
          urlRule: 'http://127.0.0.1:${server.port}/tts?t={{speakTextEncoded}}',
          allowLocalTarget: false,
        );
        final synth = LegadoHttpTtsSynthesizer();
        await expectLater(
          synth.synthesize(rule: blockedRule, text: '测试', rate: 1.0),
          throwsA(isA<LegadoHttpTtsException>()),
        );

        final allowedRule = blockedRule.copyWith(allowLocalTarget: true);
        final audio = await synth.synthesize(
          rule: allowedRule,
          text: '测试朗读',
          rate: 1.5,
        );
        expect(audio.bytes, fakeMp3);
        expect(audio.contentType, 'audio/mpeg');
      },
    );

    test(
      'parses inline base64 JSON audio and rejects redirects & cross-origin audioUrl',
      () async {
        server.listen((req) async {
          if (req.uri.path == '/inline') {
            req.response.headers.set('content-type', 'application/json');
            req.response.write(
              jsonEncode({'audioBase64': base64.encode(fakeMp3)}),
            );
            await req.response.close();
          } else if (req.uri.path == '/redirect') {
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(
              'location',
              'http://169.254.169.254/latest',
            );
            await req.response.close();
          } else if (req.uri.path == '/cross-origin') {
            req.response.headers.set('content-type', 'application/json');
            req.response.write(
              jsonEncode({'audioUrl': 'http://evil.example/a.mp3'}),
            );
            await req.response.close();
          } else if (req.uri.path == '/secret-error') {
            req.response.statusCode = 200;
            req.response.headers.set('content-type', 'application/json');
            req.response.write(
              jsonEncode({
                'error':
                    'invalid token=super-secret-xyz at https://internal/path',
              }),
            );
            await req.response.close();
          }
        });

        final synth = LegadoHttpTtsSynthesizer();
        final inlineAudio = await synth.synthesize(
          rule: LegadoHttpTtsRule(
            id: 'inline',
            name: 'inline',
            urlRule:
                'http://127.0.0.1:${server.port}/inline?t={{speakTextEncoded}}',
            allowLocalTarget: true,
          ),
          text: '测试',
          rate: 1.0,
        );
        expect(inlineAudio.bytes, fakeMp3);

        await expectLater(
          synth.synthesize(
            rule: LegadoHttpTtsRule(
              id: 'redir',
              name: 'redir',
              urlRule: 'http://127.0.0.1:${server.port}/redirect',
              allowLocalTarget: true,
            ),
            text: '测试',
            rate: 1.0,
          ),
          throwsA(
            isA<LegadoHttpTtsException>().having(
              (e) => e.message,
              'message',
              contains('重定向'),
            ),
          ),
        );

        await expectLater(
          synth.synthesize(
            rule: LegadoHttpTtsRule(
              id: 'cross',
              name: 'cross',
              urlRule: 'http://127.0.0.1:${server.port}/cross-origin',
              allowLocalTarget: true,
            ),
            text: '测试',
            rate: 1.0,
          ),
          throwsA(
            isA<LegadoHttpTtsException>().having(
              (e) => e.message,
              'message',
              contains('同一服务器'),
            ),
          ),
        );

        await expectLater(
          synth.synthesize(
            rule: LegadoHttpTtsRule(
              id: 'redact',
              name: 'redact',
              urlRule: 'http://127.0.0.1:${server.port}/secret-error',
              allowLocalTarget: true,
            ),
            text: '测试',
            rate: 1.0,
          ),
          throwsA(
            isA<LegadoHttpTtsException>().having(
              (e) => e.message,
              'message',
              allOf(isNot(contains('super-secret-xyz')), contains('<已隐藏>')),
            ),
          ),
        );
      },
    );

    test('supports request cancellation and timeout', () async {
      final held = Completer<void>();
      server.listen((req) async {
        await held.future;
        req.response.statusCode = 200;
        await req.response.close();
      });

      final synth = LegadoHttpTtsSynthesizer();
      final cancel = BackendRequest();
      final future = synth.synthesize(
        rule: LegadoHttpTtsRule(
          id: 'cancel',
          name: 'cancel',
          urlRule: 'http://127.0.0.1:${server.port}/slow',
          allowLocalTarget: true,
          timeoutMs: 5000,
        ),
        text: '测试取消',
        rate: 1.0,
        cancellation: cancel,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      cancel.cancel();
      await expectLater(future, throwsA(isA<BackendRequestAborted>()));
      held.complete();
    });
  });

  group('LegadoHttpTtsStore & AudioPreferences', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      LegadoHttpTtsStore.instance.resetForTest();
      AudioPreferences.instance.resetForTest();
    });

    test(
      'persists rules, selection, and ListenEngine.http preference',
      () async {
        final store = LegadoHttpTtsStore.instance;
        final rule = LegadoHttpTtsRule(
          id: 'my-http-tts',
          name: '自定义在线语音',
          urlRule: 'https://tts.example.com/speak?text={{speakTextEncoded}}',
        );
        await store.saveRule(rule);
        await store.select(rule.id);
        await AudioPreferences.instance.setListenEngine(ListenEngine.http);

        store.resetForTest();
        AudioPreferences.instance.resetForTest();
        await store.load();
        await AudioPreferences.instance.load();

        expect(store.rules.map((r) => r.id), ['my-http-tts']);
        expect(store.selectedRule?.name, '自定义在线语音');
        expect(AudioPreferences.instance.listenEngine.value, ListenEngine.http);
      },
    );
  });
}
