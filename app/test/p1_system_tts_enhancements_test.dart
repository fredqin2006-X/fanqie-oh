import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/desktop_listening_volume.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/audio/tts_live_control_sheet.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart' show MemoryReaderStore;
import 'support/flutter_test_compat.dart';

const _methods = MethodChannel('fqapp/system_tts');
const _eventMethods = MethodChannel('fqapp/system_tts_events');
const _playerMethods = MethodChannel('fqapp/native_player');
const _codec = StandardMethodCodec();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  Future<void> emitTtsEvent(Map<String, Object?> event) async {
    await messenger.handlePlatformMessage(
      _eventMethods.name,
      _codec.encodeSuccessEnvelope(event),
      (_) {},
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_playerMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'engines') {
        return {
          'defaultEngine': 'com.google.android.tts',
          'engines': [
            {'package': 'com.google.android.tts', 'label': 'Google 语音服务'},
            {'package': 'org.multitts', 'label': 'MultiTTS'},
          ],
        };
      }
      if (call.method == 'voices') {
        return [
          {
            'name': 'en-us-x-sfg-local',
            'locale': 'en-US',
            'label': '英语 (美国) · en-us',
            'network': false,
            'quality': 400,
          },
          {
            'name': 'zh-cn-network-1',
            'locale': 'zh-CN',
            'label': '中文 (在线) · 女声',
            'network': true,
            'quality': 500,
          },
          {
            'name': 'zh-cn-local-1',
            'locale': 'zh-CN',
            'label': '中文 (离线) · 晓晓',
            'network': false,
            'quality': 400,
          },
        ];
      }
      if (call.method == 'initialize') return 300;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_eventMethods, null);
    messenger.setMockMethodCallHandler(_methods, null);
    messenger.setMockMethodCallHandler(_playerMethods, null);
  });

  test(
    'SystemTtsPreferences clamps/persists pitch & voice, copyWith keeps volume, and SystemTtsVoice sorts Chinese local first',
    () async {
      const initial = SystemTtsPreferences(
        engine: 'com.google.android.tts',
        rate: 1.4,
        pitch: 1.3,
        voice: 'zh-cn-local-1',
        volume: 0.75,
      );
      await initial.save();

      final loaded = await SystemTtsPreferences.load();
      expect(loaded.engine, 'com.google.android.tts');
      expect(loaded.rate, 1.4);
      expect(loaded.pitch, 1.3);
      expect(loaded.voice, 'zh-cn-local-1');
      expect(loaded.volume, 0.75);

      // copyWith preserves volume when updating pitch/rate.
      final updated = loaded.copyWith(pitch: 1.8);
      expect(updated.volume, 0.75);
      expect(updated.voice, 'zh-cn-local-1');
      expect(updated.pitch, 1.8);

      // Voice sorting puts Chinese local first, then Chinese network, then non-Chinese.
      final voices = await SystemTts.voices();
      expect(voices.map((v) => v.name).toList(), [
        'zh-cn-local-1',
        'zh-cn-network-1',
        'en-us-x-sfg-local',
      ]);
    },
  );

  test(
    'SystemTtsPlayback supports live mid-narration speed, pitch, and voice changes via QUEUE_FLUSH without losing position',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-1',
        title: '测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText(
          '第一句朗读测试。第二句紧随其后。第三句压轴登场。',
        ),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final initialSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(initialSpeaks, isNotEmpty);
      expect(initialSpeaks.first.arguments['queue'], isFalse);

      // Live rate adjustment while narrating -> calls setRate + flushes queue from current sentence!
      calls.clear();
      await playback.setLiveRate(1.8);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.rate, 1.8);
      expect(
        calls.any((c) => c.method == 'setRate' && c.arguments['rate'] == 1.8),
        isTrue,
      );
      final afterRateSpeaks = calls.where((c) => c.method == 'speak').toList();
      expect(afterRateSpeaks, isNotEmpty);
      expect(afterRateSpeaks.first.arguments['queue'], isFalse);
      expect(afterRateSpeaks.first.arguments['text'], '第一章\n');

      // Live pitch & voice changes -> call setPitch / setVoice + flush current sentence!
      calls.clear();
      await playback.setLivePitch(1.4);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.pitch, 1.4);
      expect(
        calls.any((c) => c.method == 'setPitch' && c.arguments['pitch'] == 1.4),
        isTrue,
      );

      calls.clear();
      await playback.setLiveVoice('zh-cn-local-1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.voice, 'zh-cn-local-1');
      expect(
        calls.any(
          (c) =>
              c.method == 'setVoice' && c.arguments['voice'] == 'zh-cn-local-1',
        ),
        isTrue,
      );
    },
  );

  test(
    'SystemTtsPlayback sleep timer supports end-of-chapter pause isolated from AudioPreferences and timed countdown',
    () async {
      final book = SystemTtsBook(
        bookId: 'book-2',
        title: '定时测试书',
        chapters: [
          Chapter(itemId: 'ch-1', title: '第一章', volumeName: ''),
          Chapter(itemId: 'ch-2', title: '第二章', volumeName: ''),
        ],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('本章只有一句话。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);

      playback.start();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Minute timer sets countdown & cancels cleanly.
      playback.setSleepTimer(const SleepTimerChoice.minutes(15));
      expect(playback.hasSleepTimer, isTrue);
      expect(playback.sleepRemaining, isNotNull);
      expect(playback.sleepRemaining!.inMinutes, greaterThanOrEqualTo(14));
      playback.cancelSleepTimer();
      expect(playback.hasSleepTimer, isFalse);

      // End-of-chapter timer pauses after current chapter finishes without advancing to ch-2.
      playback.setSleepTimer(const SleepTimerChoice.endOfChapter());
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(AudioPreferences.instance.sleepAtChapterEnd, isFalse);

      final spokenCalls = calls.where((c) => c.method == 'speak').toList();
      expect(spokenCalls.map((c) => c.arguments['text']), [
        '第一章\n',
        '本章只有一句话。',
      ]);
      for (final call in spokenCalls) {
        final utteranceId = call.arguments['id'] as String;
        await emitTtsEvent({'type': 'start', 'id': utteranceId});
        await emitTtsEvent({'type': 'done', 'id': utteranceId});
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(playback.index, 0);
      expect(playback.wantPlay, isFalse);
      expect(playback.sleepAtChapterEnd, isFalse);
    },
  );

  test(
    'TTS counts whole chapters and stops before opening the third chapter',
    () async {
      final playback = SystemTtsPlayback(
        SystemTtsBook(
          bookId: 'timed-book',
          title: '定时测试',
          chapters: [
            for (var i = 1; i <= 3; i++)
              Chapter(itemId: 'ch-$i', title: '第$i章', volumeName: ''),
          ],
          startIndex: 0,
          initialContent: ChapterContent.fromCacheText('第一段。'),
          textLoader: (chapter) async => '下一段。',
          historyStore: MemoryReaderStore(),
        ),
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(playback.close);
      playback.start();
      playback.setSleepTimer(const SleepTimerChoice.chapters(2));
      Future<void> finishChapter() async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        final pieces = calls.where((c) => c.method == 'speak').toList();
        expect(pieces, hasLength(2));
        calls.clear();
        for (final piece in pieces) {
          final id = piece.arguments['id'];
          await emitTtsEvent({'type': 'start', 'id': id});
          await emitTtsEvent({'type': 'done', 'id': id});
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      await finishChapter();
      expect(playback.index, 1);
      expect(playback.wantPlay, isTrue);
      expect(playback.sleepChoice, const SleepTimerChoice.endOfChapter());
      await finishChapter();
      expect(playback.index, 1);
      expect(playback.wantPlay, isFalse);
      expect(playback.hasSleepTimer, isFalse);
      expect(calls.where((c) => c.method == 'speak'), isEmpty);
    },
  );

  for (final http in [false, true]) {
    test(
      'desktop speech applies listening volume before output and during playback (http=$http)',
      () async {
        debugDefaultTargetPlatformOverride = http
            ? TargetPlatform.windows
            : TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        DesktopListeningVolume.resetForTest();
        addTearDown(DesktopListeningVolume.resetForTest);
        DesktopListeningVolume.select(.34);
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        messenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => Directory.systemTemp.path,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(pathChannel, null),
        );
        final players = <ControlledNativePlayer>[];
        final playback = SystemTtsPlayback(
          SystemTtsBook(
            bookId: 'desktop-speech',
            title: '音量测试',
            chapters: [Chapter(itemId: 'ch-1', title: '第一章', volumeName: '')],
            startIndex: 0,
            initialContent: ChapterContent.fromCacheText('第二句。'),
            historyStore: MemoryReaderStore(),
          ),
          httpRule: http
              ? const LegadoHttpTtsRule(
                  id: '1',
                  name: 'mock',
                  urlRule: 'https://example.invalid',
                )
              : null,
          httpSynthesizer: _TestSynthesizer(),
          httpPlayerFactory: () {
            final player = ControlledNativePlayer();
            players.add(player);
            return player;
          },
          beforePlay: () async {},
          onStop: () {},
        );
        addTearDown(playback.close);
        playback.start();
        Future<void> until(bool Function() ready) async {
          final watch = Stopwatch()..start();
          while (!ready() &&
              playback.error == null &&
              watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(playback.error, isNull);
          expect(ready(), isTrue);
        }

        await until(
          () => http
              ? players.isNotEmpty && players.first.isPlaying
              : calls.any((c) => c.method == 'speak'),
        );
        if (http) {
          expect(
            players.first.calls,
            containsAllInOrder(['volume:0.34', 'play']),
          );
        } else {
          expect(
            calls.map((c) => c.method),
            containsAllInOrder(['initialize', 'setVolume', 'speak']),
          );
          expect(
            calls
                .firstWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            .34,
          );
        }
        DesktopListeningVolume.select(.21);
        await playback.applyListeningVolume();
        if (http) {
          expect(players.first.calls, contains('volume:0.21'));
          players.first.emitCompleted();
          await until(() => players.length == 2 && players.last.isPlaying);
          expect(
            players.last.calls,
            containsAllInOrder(['volume:0.21', 'play']),
          );
        } else {
          expect(
            calls.lastWhere((c) => c.method == 'setVolume').arguments['volume'],
            .21,
          );
          final oldId = calls
              .lastWhere((c) => c.method == 'speak')
              .arguments['id'];
          final beforeMute = calls.length;
          DesktopListeningVolume.select(.6);
          final dragging = playback.applyListeningVolume();
          DesktopListeningVolume.select(0);
          await playback.applyListeningVolume();
          await dragging;
          final restarted = calls.skip(beforeMute);
          expect(
            restarted.map((c) => c.method),
            containsAllInOrder(['stop', 'setVolume', 'speak']),
          );
          expect(
            restarted
                .firstWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            0,
          );
          final current = restarted.singleWhere((c) => c.method == 'speak');
          expect(current.arguments['id'], isNot(oldId));
          expect(
            restarted
                .lastWhere((c) => c.method == 'setVolume')
                .arguments['volume'],
            0,
          );
          await emitTtsEvent({'type': 'done', 'id': oldId});
          expect(playback.completed, isFalse);
          expect(restarted.where((c) => c.method == 'speak'), hasLength(1));
          await emitTtsEvent({'type': 'done', 'id': current.arguments['id']});
          await until(
            () => restarted.where((c) => c.method == 'speak').length == 2,
          );
          expect(
            restarted.lastWhere((c) => c.method == 'speak').arguments['text'],
            '第二句。',
          );
          await playback.pause();
          final paused = calls.length;
          DesktopListeningVolume.select(.4);
          await playback.applyListeningVolume();
          expect(
            calls.skip(paused).map((c) => c.method),
            isNot(contains('speak')),
          );
        }
      },
    );
  }

  for (final http in [false, true]) {
    for (final chapterCount in [2, 3]) {
      test(
        'resume after two timed chapters (http=$http, chapters=$chapterCount)',
        () async {
          const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
          final notices = <Map>[];
          final bodyGate = Completer<void>();
          if (http) {
            messenger.setMockMethodCallHandler(_playerMethods, (call) async {
              if (call.method == 'startListenForeground') {
                notices.add(call.arguments as Map);
              }
              return null;
            });
            messenger.setMockMethodCallHandler(
              pathChannel,
              (_) async => Directory.systemTemp.path,
            );
            addTearDown(
              () => messenger.setMockMethodCallHandler(pathChannel, null),
            );
          }
          final players = <ControlledNativePlayer>[];
          final playback = SystemTtsPlayback(
            SystemTtsBook(
              bookId: 'resume-test',
              title: '定时续播',
              chapters: [
                for (var i = 1; i <= chapterCount; i++)
                  Chapter(itemId: 'ch-$i', title: '第$i章', volumeName: ''),
              ],
              startIndex: 0,
              initialContent: ChapterContent.fromCacheText('第一段。'),
              textLoader: (_) async => '下一段。',
              historyStore: MemoryReaderStore(),
            ),
            httpRule: http
                ? const LegadoHttpTtsRule(
                    id: '1',
                    name: 'mock',
                    urlRule: 'https://example.invalid',
                  )
                : null,
            httpSynthesizer: _TestSynthesizer(bodyGate.future),
            httpPlayerFactory: () {
              final player = ControlledNativePlayer();
              players.add(player);
              return player;
            },
            beforePlay: () async {},
            onStop: () {},
          );
          addTearDown(playback.close);
          addTearDown(() {
            if (!bodyGate.isCompleted) bodyGate.complete();
          });
          playback.start();
          playback.setSleepTimer(const SleepTimerChoice.chapters(2));

          // 等到播放器真正起播或引擎收到指令，避免靠固定延时猜测异步队列状态。
          Future<void> waitFor(bool Function() ready) async {
            final watch = Stopwatch()..start();
            while (!ready() &&
                playback.error == null &&
                watch.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(playback.error, isNull);
            expect(ready(), isTrue);
          }

          final spoken = calls.where((c) => c.method == 'speak');
          Future<void> waitForAudio(int i) => waitFor(
            () => http
                ? players.length > i && players[i].isPlaying
                : spoken.length > i,
          );

          // 每章各有标题和一个正文片段。
          for (var i = 0; i < 4; i++) {
            await waitForAudio(i);
            if (http) {
              notices.clear();
              players[i].emitCompleted();
              if (i == 0) {
                // Title finished. Keep the next HTTP request pending.
                await waitFor(() => playback.loading && notices.isNotEmpty);
                expect(notices.last['playing'], isFalse);
                expect(notices.last['playWhenReady'], isTrue);
                expect(notices.last['textProgressPercent'], 50);
                bodyGate.complete();
              }
            } else {
              final id = spoken.elementAt(i).arguments['id'];
              await emitTtsEvent({'type': 'start', 'id': id});
              await emitTtsEvent({'type': 'done', 'id': id});
            }
          }
          await waitFor(() => !playback.wantPlay);
          expect(playback.index, 1);
          expect(playback.completed, isTrue);
          expect(playback.hasSleepTimer, isFalse);
          expect(http ? players.length : spoken.length, 4);
          await playback.resume();
          await waitForAudio(4);
          expect(playback.index, chapterCount - 1);
          expect(playback.completed, isFalse);
          expect(ListeningSession.instance.playing, isTrue);
        },
      );
    }
  }

  testWidgets(
    'SystemTtsSettingsPage renders voice picker, rate & pitch sliders, and preview button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: const SystemTtsSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tts-voice-picker')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-rate-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-pitch-slider')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-preview-button')), findsOneWidget);

      // Pick Chinese local voice from sheet.
      await tester.tap(find.byKey(const ValueKey('tts-voice-picker')));
      await tester.pumpAndSettle();
      expect(find.text('中文 (离线) · 晓晓'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('tts-voice-option-zh-cn-local-1')),
      );
      await tester.pumpAndSettle();

      final saved = await SystemTtsPreferences.load();
      expect(saved.voice, 'zh-cn-local-1');

      // Tap preview button -> invokes native preview method.
      await tester.tap(find.byKey(const ValueKey('tts-preview-button')));
      await tester.pumpAndSettle();
      expect(calls.any((c) => c.method == 'preview'), isTrue);
    },
  );

  testWidgets(
    'showTtsLiveControlSheet adjusts rate, pitch, and sleep timer live',
    (tester) async {
      final book = SystemTtsBook(
        bookId: 'book-3',
        title: '面板测试书',
        chapters: [Chapter(itemId: 'ch-1', title: '第一章', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent.fromCacheText('测试朗读正文。'),
        historyStore: MemoryReaderStore(),
      );
      final playback = SystemTtsPlayback(
        book,
        beforePlay: () async {},
        onStop: () {},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showTtsLiveControlSheet(context, playback),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('tts-live-control-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('tts-live-rate-1.5')));
      await tester.pumpAndSettle();
      expect(playback.rate, 1.5);

      await tester.tap(find.byKey(const ValueKey('tts-timer-30')));
      await tester.pump();
      expect(playback.hasSleepTimer, isTrue);
      expect(find.textContaining('剩余播放'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tts-timer-chapter')));
      await tester.pump();
      expect(playback.sleepAtChapterEnd, isTrue);
      expect(find.text('剩余本章'), findsOneWidget);

      for (final chapters in [true, false]) {
        final chip = find.byKey(
          ValueKey(chapters ? 'tts-timer-chapters' : 'tts-timer-minutes'),
        );
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('sleep_custom_value')),
          '8',
        );
        await tester.pump();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(
          playback.sleepChoice,
          chapters
              ? const SleepTimerChoice.chapters(8)
              : const SleepTimerChoice.minutes(8),
        );
        if (chapters) expect(find.text('剩余 8 章'), findsOneWidget);
      }

      playback.cancelSleepTimer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await playback.close();
    },
  );
}

class _TestSynthesizer extends LegadoHttpTtsSynthesizer {
  _TestSynthesizer([this.bodyGate]);
  final Future<void>? bodyGate;

  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    if (text == '第一段。') await bodyGate;
    return LegadoHttpTtsAudio(
      bytes: Uint8List.fromList([1, 2, 3]),
      contentType: 'audio/mpeg',
    );
  }
}
