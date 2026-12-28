import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/narration_sentence.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/platform_capabilities.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/widgets/reader/reader_player_pill.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  Completer<int>? initialization;

  test(
    'Linux volume clamps, persists and keeps other platform wire contracts',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await SystemTts.initialize(await SystemTtsPreferences.load());
      expect((calls.last.arguments as Map).containsKey('volume'), isFalse);
      for (final value in [-1.0, 0.0, 0.5, 1.0, 2.0, double.nan]) {
        final prefs = SystemTtsPreferences(volume: value);
        await prefs.save();
        final loaded = await SystemTtsPreferences.load();
        expect(loaded.volume, prefs.safeVolume);
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        await SystemTts.initialize(loaded);
        expect((calls.last.arguments as Map)['volume'], prefs.safeVolume);
      }
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        await SystemTts.initialize(const SystemTtsPreferences());
        expect((calls.last.arguments as Map).containsKey('volume'), isFalse);
      }
      debugDefaultTargetPlatformOverride = null;
    },
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    initialization = null;
    messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_playerMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      if (call.method == 'initialize') return initialization?.future ?? 4000;
      return null;
    });
  });

  test('Windows rejects old TTS requests before any plugin call', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final pluginCalls = <MethodCall>[];
    const plugin = MethodChannel('flutter_tts');
    messenger.setMockMethodCallHandler(plugin, (call) async {
      pluginCalls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(plugin, null));
    DesktopPlatform.instance.initializeSpeech();
    ByteData? callbackReply;
    await messenger.handlePlatformMessage(
      plugin.name,
      _codec.encodeMethodCall(const MethodCall('speak.onComplete')),
      (reply) => callbackReply = reply,
    );
    expect(
      callbackReply,
      isNull,
      reason: 'Windows must not bind a FlutterTts callback',
    );
    final unavailable = throwsA(
      isA<PlatformException>().having(
        (error) => error.message,
        'message',
        windowsSystemTtsUnavailableMessage,
      ),
    );
    for (final call in <Future<Object?> Function()>[
      SystemTts.engines,
      () => SystemTts.initialize(const SystemTtsPreferences()),
      () => SystemTts.speak('text', 'id'),
      SystemTts.stop,
      SystemTts.openSettings,
      () =>
          DesktopPlatform.instance.invoke('fqapp/system_tts', 'engines', null),
    ]) {
      await expectLater(call(), unavailable);
    }
    expect(calls, isEmpty);
    expect(pluginCalls, isEmpty);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_eventMethods, null);
    messenger.setMockMethodCallHandler(_methods, null);
    messenger.setMockMethodCallHandler(_playerMethods, null);
  });

  List<MethodCall> spoken() => calls.where((c) => c.method == 'speak').toList();
  Future<void> event(Map<String, Object?> data) =>
      messenger.handlePlatformMessage(
        _eventMethods.name,
        _codec.encodeSuccessEnvelope(data),
        (_) {},
      );

  SystemTtsPlayback session({
    Future<void> Function()? gate,
    String text = '正文。',
    String chapterTitle = '第一章',
    Future<String> Function(Chapter)? loader,
    TextReplacementStore? replacements,
  }) => SystemTtsPlayback(
    SystemTtsBook(
      bookId: 'local:book',
      title: '本地书',
      chapters: [
        Chapter(itemId: 'c1', title: chapterTitle, volumeName: '正文'),
        Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
      ],
      startIndex: 0,
      localOnly: true,
      initialContent: ChapterContent.fromPlainText(text),
      textLoader: loader,
      replacementStore: replacements,
    ),
    beforePlay: gate ?? () async {},
    onStop: () {},
  );

  testWidgets(
    'saving rules closes a running system session and clears highlight',
    (tester) async {
      final replacements = TextReplacementStore();
      await replacements.load();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session(replacements: replacements);
      playback.start();
      await tester.pump();
      expect(spoken(), isNotEmpty);
      await replacements.save(
        enabled: true,
        rules: [
          const TextReplacementRule(id: 'r', pattern: '正文', replacement: '新正文'),
        ],
      );
      await tester.pump();
      expect(playback.closed, isTrue);
      expect(ListeningSession.instance.sentenceRange, isNull);
      await playback.close();
      await tester.pump();
    },
  );

  testWidgets('rules changed before queued TTS start prevent stale speech', (
    tester,
  ) async {
    final replacements = TextReplacementStore();
    await replacements.load();
    final playback = session(replacements: replacements);
    await replacements.save(
      enabled: true,
      rules: [
        const TextReplacementRule(id: 'r', pattern: '正文', replacement: '新正文'),
      ],
    );
    playback.start();
    await tester.pump();
    expect(spoken(), isEmpty);
    expect(playback.closed, isTrue);
    await playback.close();
    await tester.pump();
  });

  testWidgets('pause invalidates a pending engine initialization', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    initialization = Completer<int>();
    final playback = session();
    try {
      playback.start();
      await tester.pump();
      expect(calls.any((c) => c.method == 'initialize'), isTrue);
      await playback.pause();
      initialization!.complete(4000);
      await tester.pump();
      expect(spoken(), isEmpty);
      expect(playback.wantPlay, isFalse);
    } finally {
      if (!initialization!.isCompleted) initialization!.complete(4000);
      await playback.close();
      await tester.pump();
    }
  });

  testWidgets(
    'closing during next local chapter load rejects its late result',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final chapter = Completer<String>();
      final requested = <String>[];
      final playback = session(
        loader: (c) {
          requested.add(c.itemId);
          return chapter.future;
        },
      );
      try {
        playback.start();
        await tester.pump();
        final spokenCalls = spoken();
        expect(spokenCalls.map((c) => (c.arguments as Map)['text']), [
          '第一章\n',
          '正文。',
        ]);
        for (final call in spokenCalls) {
          await event({'type': 'done', 'id': (call.arguments as Map)['id']});
          await tester.pump();
        }
        expect(requested, ['c2']);
        await playback.close();
        chapter.complete('迟到的第二章');
        await tester.pump();
        expect(spoken(), hasLength(2));
        expect(ListeningSession.instance.bookId, isNull);
      } finally {
        if (!chapter.isCompleted) chapter.complete('第二章');
        await playback.close();
        await tester.pump();
      }
    },
  );

  group('Android speech notifications', () {
    final notices = <Map>[];
    Completer<void>? pendingNotice;
    setUp(() {
      notices.clear();
      pendingNotice = null;
      messenger.setMockMethodCallHandler(_playerMethods, (call) async {
        if (call.method == 'startListenForeground') {
          notices.add(call.arguments as Map);
          await pendingNotice?.future;
        }
        return null;
      });
    });
    Future<void> action(String name, {Map? from, double fraction = 0.5}) async {
      final notice = from ?? notices.last;
      await messenger.handlePlatformMessage(
        _playerMethods.name,
        _codec.encodeMethodCall(
          MethodCall('onNotificationAction', {
            'action': name,
            'owner': notice['owner'],
            'chapterId': notice['chapterId'],
            if (name == 'seekTo')
              'positionMs': ((notice['durationMs'] as int) * fraction).round(),
          }),
        ),
        (_) {},
      );
    }

    testWidgets('initialization uses only the latest seek when speech starts', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      initialization = Completer<int>();
      final playback = session(text: '甲乙丙丁戊己');
      try {
        playback.start();
        await tester.pump();
        final init = notices.last;
        expect(init['durationMs'], greaterThan(0));
        expect(init['seekSupported'], isTrue);
        await action('seekTo', fraction: .7);
        await action('seekTo');
        await tester.pump();
        expect(spoken(), isEmpty);
        initialization!.complete(4000);
        await tester.pump();
        expect(playback.progress, .5);
        expect((spoken().first.arguments as Map)['text'], '乙丙丁戊己');
      } finally {
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets('speech errors disable seeking until retry', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session(text: '甲乙丙丁戊己');
      try {
        playback.start();
        await tester.pump();
        await event({
          'type': 'error',
          'id': (spoken().first.arguments as Map)['id'],
        });
        await tester.pump();
        final notice = notices.last;
        expect(notice['seekSupported'], isFalse);
        final offset = playback.progress;
        await action('seekTo');
        await tester.pump();
        expect(playback.progress, offset);
        expect(playback.wantPlay, isFalse);
        await playback.resume();
        await tester.pump();
        expect(notices.last['seekSupported'], isTrue);
      } finally {
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets('seeking waits for beforePlay during resume', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      Completer<void>? gate;
      final playback = session(
        text: '甲乙丙丁戊己',
        gate: () async {
          await gate?.future;
        },
      );
      try {
        playback.start();
        await tester.pump();
        await playback.pause();
        await tester.pump();
        final n = spoken().length;
        gate = Completer<void>();
        await action('play');
        await tester.pump();
        expect(spoken(), hasLength(n));
        await action('seekTo');
        await tester.pump();
        expect(spoken(), hasLength(n));
        gate.complete();
        await tester.pump();
        expect((spoken()[n].arguments as Map)['text'], '乙丙丁戊己');
        expect(playback.progress, .5);
      } finally {
        if (gate != null && !gate.isCompleted) gate.complete();
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets('pause cancels a pending resume without losing its seek', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      Completer<void>? gate;
      final playback = session(
        text: '甲乙丙丁戊己',
        gate: () async {
          await gate?.future;
        },
      );
      try {
        playback.start();
        await tester.pump();
        await playback.pause();
        await tester.pump();
        final count = spoken().length;
        gate = Completer<void>();
        final pending = playback.resume();
        await action('seekTo');
        await playback.pause();
        gate.complete();
        await pending;
        await tester.pump();
        expect(spoken(), hasLength(count));
        expect(playback.wantPlay, isFalse);
        expect(playback.progress, .5);
        await playback.resume();
        await tester.pump();
        expect((spoken()[count].arguments as Map)['text'], '乙丙丁戊己');
      } finally {
        if (gate != null && !gate.isCompleted) gate.complete();
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets('rapid seeks then pause and resume respect latest', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session(text: '甲乙丙丁戊己');
      try {
        playback.start();
        await tester.pump();
        final stale = spoken();
        pendingNotice = Completer<void>();
        await action('seekTo', fraction: .6);
        await tester.pump();
        await action('seekTo', fraction: .7);
        await action('pause');
        await action('seekTo', fraction: .8);
        pendingNotice!.complete();
        await tester.pump();
        for (final call in stale) {
          for (final name in ['range', 'done', 'error']) {
            await event({
              'type': name,
              'id': (call.arguments as Map)['id'],
              'start': 1,
            });
          }
        }
        await tester.pump();
        expect(spoken(), hasLength(stale.length));
        expect(playback.progress, .8);
        expect(playback.wantPlay, isFalse);
        expect(playback.error, isNull);
        await playback.resume();
        await tester.pump();
        expect((spoken().last.arguments as Map)['text'], '戊己');
      } finally {
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets(
      'a late seek cannot move the next chapter while a notice is pending',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final playback = session(text: '甲乙丙丁戊己', loader: (c) async => '天地玄黄宇宙');
        try {
          playback.start();
          await tester.pump();
          final old = notices.last;
          pendingNotice = Completer<void>();
          await playback.pause();
          await tester.pump();
          final next = playback.openChapter(1);
          await tester.pump();
          await action('seekTo', from: old);
          pendingNotice!.complete();
          await tester.pump();
          await next;
          expect(playback.progress, 0);
        } finally {
          await playback.close();
          await tester.pump();
        }
      },
    );
    testWidgets(
      'minute changes refresh the notification within the same percent',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final playback = session(text: '甲' * 8200, chapterTitle: '');
        try {
          playback.start();
          await tester.pump();
          expect(notices.last['durationMs'], 1804000);
          expect(notices.last['episode'], '第1章');
          notices.clear();
          await event({
            'type': 'range',
            'id': (spoken().first.arguments as Map)['id'],
            'start': 22,
          });
          await tester.pump(const Duration(milliseconds: 900));
          expect(notices, isEmpty);
          await tester.pump(const Duration(milliseconds: 100));
          expect(notices.single['positionMs'], 4840);
          expect(notices.last['textProgressPercent'], 0);
          final remaining =
              ((notices.last['durationMs'] - notices.last['positionMs']) /
                      60000)
                  .ceil();
          expect(remaining, 30);
        } finally {
          await playback.close();
          await tester.pump();
        }
      },
    );
    testWidgets('last ten seconds refresh within the same text percent', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session(text: '甲' * 200, chapterTitle: '');
      try {
        playback.start();
        await tester.pump();
        final id = (spoken().first.arguments as Map)['id'];
        // 58/200 is exactly 29%. At 154 and 155 the label crosses ten
        // seconds (10.12s to 9.90s), while the integer percent stays at 77.
        for (final start in [58, 154, 155]) {
          notices.clear();
          await event({'type': 'range', 'id': id, 'start': start});
          await tester.pump(const Duration(seconds: 1));
          expect(notices.single['textProgressPercent'], start == 58 ? 29 : 77);
          expect(notices.single['positionMs'], start * 220);
        }
      } finally {
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets('minute changes use the Android float playback rate', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await const SystemTtsPreferences(rate: 1.3).save();
      // 858000 ms is exactly 11 minutes at 1.3, but slightly more at 1.3f.
      final playback = session(text: '甲' * 3900, chapterTitle: '');
      try {
        playback.start();
        await tester.pump();
        expect(notices.last['speed'], 1.3);
        expect(notices.last['durationMs'], 858000);
        notices.clear();
        await event({
          'type': 'range',
          'id': (spoken().first.arguments as Map)['id'],
          'start': 1,
        });
        await tester.pump(const Duration(seconds: 1));
        expect(notices.single['positionMs'], 220);
        expect(notices.single['textProgressPercent'], 0);
      } finally {
        await playback.close();
        await tester.pump();
      }
    });
    testWidgets(
      'seeking back after completion restores the paused reader controls',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final playback = session(text: '甲乙丙丁。', loader: (_) async => '末章正文。');
        final viewport = ChangeNotifier();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ReaderPlayerPillHost(
                bookId: 'local:book',
                viewportChanges: viewport,
                highlightOnScreen: () => true,
                animate: false,
                child: const SizedBox(),
              ),
            ),
          ),
        );
        try {
          playback.start();
          await tester.pump();
          await tester.pumpAndSettle();
          expect(find.text('暂停播放'), findsOneWidget);
          // Both chapters have a title and one sentence each.
          for (var i = 0; i < 4; ++i) {
            final id = (spoken()[i].arguments as Map)['id'];
            await event({'type': 'done', 'id': id});
            await tester.pump();
          }
          final reader = ListeningSession.instance;
          expect(playback.completed, isTrue);
          expect(reader.completed, isTrue);
          expect(notices.last['chapterId'], 'c2');
          expect(notices.last['seekSupported'], isTrue);
          expect(notices.last['textProgressPercent'], 100);
          expect(notices.last['playing'], isFalse);

          await tester.pumpAndSettle();
          expect(find.text('继续播放'), findsNothing);
          await action('seekTo', fraction: .6);
          await tester.pumpAndSettle();
          expect(spoken(), hasLength(4));
          expect(playback.completed, isFalse);
          expect(playback.wantPlay, isFalse);
          expect(notices.last['playing'], isFalse);
          expect(notices.last['textProgressPercent'], 55);
          expect(reader.playing, isFalse);
          expect(reader.progress, closeTo(5 / 9, 1e-6));
          expect(find.text('继续播放'), findsOneWidget);
          expect(
            reader.completed,
            isFalse,
            reason:
                'ReaderPlayerPillHost hides the paused play control while this flag is true.',
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          viewport.dispose();
          await playback.close();
          await tester.pump();
        }
      },
    );
  });

  testWidgets('Android speech seeking replaces the queue and respects pause', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    late Map notice;
    messenger.setMockMethodCallHandler(_playerMethods, (call) async {
      if (call.method == 'startListenForeground') {
        notice = call.arguments as Map;
      }
      return null;
    });
    final playback = session(text: '甲😀乙丙丁');
    Future<void> seek(double fraction, {String chapter = 'c1'}) async {
      await messenger.handlePlatformMessage(
        _playerMethods.name,
        _codec.encodeMethodCall(
          MethodCall('onNotificationAction', {
            'action': 'seekTo',
            'owner': notice['owner'],
            'chapterId': chapter,
            'positionMs': ((notice['durationMs'] as int) * fraction).round(),
          }),
        ),
        (_) {},
      );
      await tester.pump();
    }

    try {
      playback.start();
      await tester.pump();
      final original = spoken();
      final oldId = (original.first.arguments as Map)['id'];
      await seek(.6, chapter: 'old');
      expect(spoken(), hasLength(original.length));
      await seek(.6);
      expect((spoken().last.arguments as Map)['text'], '😀乙丙丁');
      expect((spoken().last.arguments as Map)['queue'], isFalse);
      await event({'type': 'done', 'id': oldId});
      await tester.pump();
      expect(playback.progress, .5);
      await playback.pause();
      await tester.pump();
      final count = spoken().length;
      final duration = notice['durationMs'];
      await seek(1);
      expect(notice['playing'], isFalse);
      expect(notice['textProgressPercent'], 90);
      expect(spoken(), hasLength(count));
      await playback.applyPreferences(const SystemTtsPreferences(rate: 2));
      await tester.pump();
      expect(notice['durationMs'], duration);
      expect(notice['speed'], 2);
      await playback.resume();
      await tester.pump();
      expect((spoken().last.arguments as Map)['text'], '丁');
    } finally {
      await playback.close();
      await tester.pump();
    }
  });

  testWidgets(
    'Android TTS coalesces ranges and anchors its estimated media clock',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final updates = <Map>[];
      messenger.setMockMethodCallHandler(_playerMethods, (call) async {
        if (call.method == 'startListenForeground') {
          updates.add(call.arguments as Map);
        }
        return null;
      });
      final playback = session(text: '甲乙丙丁。');
      try {
        playback.start();
        await tester.pump();
        final title = spoken().first.arguments as Map;
        final body = spoken().last.arguments as Map;
        await event({'type': 'start', 'id': title['id']});
        await event({'type': 'done', 'id': title['id']});
        await tester.pump();
        expect(updates.last['textProgressPercent'], 44);
        final owner = updates.last['owner'] as String;
        updates.clear();
        await event({'type': 'start', 'id': body['id']});
        for (final start in [1, 2]) {
          await event({'type': 'range', 'id': body['id'], 'start': start});
        }
        await tester.pump(const Duration(milliseconds: 900));
        expect(updates, isEmpty);
        await tester.pump(const Duration(milliseconds: 100));
        expect(updates.single['textProgressPercent'], 66);
        expect(updates.single['durationMs'], 1760);
        expect(updates.single['positionMs'], (1760 * 6 / 9).round());
        // Android adds the estimate qualifier to the remaining time.
        expect(updates.single['episode'], '第一章');
        expect(updates.single['seekSupported'], isTrue);
        await event({'type': 'range', 'id': body['id'], 'start': 3});
        await playback.pause();
        await tester.pump();
        expect(updates.last['playing'], isFalse);
        expect(updates.last['textProgressPercent'], 77);
        final pausedCount = updates.length;
        await tester.pump(const Duration(seconds: 6));
        expect(updates, hasLength(pausedCount));
        final other = NativePlayer.allocateRemoteOwner();
        NativePlayer.setRemoteCommandHandler(owner: other);
        NativePlayer.clearRemoteCommandHandler(owner: other);
        await playback.resume();
        await tester.pump();
        expect(NativePlayer.ownsRemoteOwner(owner), isTrue);
        expect(updates.last['owner'], owner);
        expect(updates.last['playing'], isTrue);
      } finally {
        await playback.close();
        await tester.pump();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'resume uses the reported range and ignores an old done callback',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session(text: '甲乙丙丁。');
      try {
        playback.start();
        await tester.pump();
        final title = spoken().first.arguments as Map;
        final oldBody = spoken().last.arguments as Map;
        expect(title['text'], '第一章\n');
        expect(oldBody['text'], '甲乙丙丁。');
        await event({'type': 'start', 'id': title['id']});
        await event({'type': 'done', 'id': title['id']});
        await tester.pump();
        await event({'type': 'range', 'id': oldBody['id'], 'start': 2});
        await playback.pause();
        await playback.resume();
        expect((spoken().last.arguments as Map)['text'], '丙丁。');
        await event({'type': 'done', 'id': oldBody['id']});
        await tester.pump();
        expect(playback.index, 0);
        expect(spoken(), hasLength(3));
        expect(ListeningSession.instance.duration, Duration.zero);
        // Offset 6 of '第一章\n甲乙丙丁。' (9 chars).
        expect(ListeningSession.instance.textProgress, closeTo(6 / 9, 0.001));
      } finally {
        await playback.close();
        await tester.pump();
      }
    },
  );

  testWidgets(
    'chunk boundaries preserve an astral character and chapter text',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final text = '${List.filled(299, '甲').join()}😀乙';
      final playback = session(text: text);
      try {
        playback.start();
        await tester.pump();
        // The chapter title is its own first utterance, followed by the
        // sentence queued straight away while it plays.
        final title = spoken().first.arguments as Map;
        expect(title['text'], '第一章\n');
        final first = spoken()[1].arguments as Map;
        expect((first['text'] as String).length, 299);
        await event({'type': 'done', 'id': first['id']});
        await tester.pump();
        final second = spoken().last.arguments as Map;
        expect(second['text'], '😀乙');
        expect('${first['text']}${second['text']}', text);
      } finally {
        await playback.close();
        await tester.pump();
      }
    },
  );

  testWidgets(
    'background disabled and engine interruptions cancel pending play',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session();
      try {
        playback.start();
        await tester.pump();
        await AudioPreferences.instance.setBackgroundPlayback(false);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(playback.wantPlay, isFalse);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await playback.resume();
        await event({'type': 'interrupted', 'id': null});
        await tester.pump();
        expect(playback.wantPlay, isFalse);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await playback.close();
        await tester.pump();
      }
    },
  );

  testWidgets(
    'Linux visibility resumes only an automatically paused TTS session',
    (tester) async {
      await AudioPreferences.instance.setBackgroundPlayback(false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session();
      try {
        playback.start();
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(playback.wantPlay, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        expect(playback.wantPlay, isFalse);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(playback.wantPlay, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        await playback.pause();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(playback.wantPlay, isFalse);
      } finally {
        await playback.close();
        await tester.pump();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Linux suspend reconnects TTS; owner replacement prevents revival',
    (tester) async {
      await AudioPreferences.instance.setBackgroundPlayback(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playback = session();
      final system = DesktopSystemSession.instance;
      try {
        playback.start();
        await tester.pump();
        expect(playback.wantPlay, isTrue);
        system.accept({'type': 'locked', 'value': true});
        await tester.pump();
        expect(playback.wantPlay, isTrue);
        system.accept({'type': 'suspend', 'value': true});
        await tester.pump();
        expect(playback.wantPlay, isFalse);
        final initializations = calls
            .where((c) => c.method == 'initialize')
            .length;
        system.accept({'type': 'locked', 'value': false});
        await tester.pump();
        expect(playback.wantPlay, isFalse);
        system.accept({'type': 'suspend', 'value': false});
        await tester.pump();
        expect(playback.wantPlay, isTrue);
        expect(
          calls.where((c) => c.method == 'initialize').length,
          greaterThan(initializations),
        );
        system.accept({'type': 'suspend', 'value': true});
        await tester.pump();
        final other = NativePlayer.allocateRemoteOwner();
        NativePlayer.setRemoteCommandHandler(owner: other);
        system.accept({'type': 'suspend', 'value': false});
        await tester.pump();
        expect(playback.wantPlay, isFalse);
        NativePlayer.clearRemoteCommandHandler(owner: other);
      } finally {
        await playback.close();
        system.accept({'type': 'locked', 'value': false});
        system.accept({'type': 'suspend', 'value': false});
        await tester.pump();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('a temporary focus loss resumes once the focus comes back', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final playback = session(text: '第一句。第二句。第三句。');
    try {
      playback.start();
      await tester.pump();
      final before = spoken().length;
      expect(before, greaterThan(0));
      // 来电：焦点被临时抢走，只能停朗读，不能交还焦点——交还了就再没有
      // GAIN，挂断后永远停在暂停态。
      await event({'type': 'interrupted', 'id': null});
      await tester.pump();
      expect(playback.wantPlay, isFalse);
      await event({'type': 'focus_resume'});
      await tester.pump();
      expect(playback.wantPlay, isTrue);
      expect(spoken().length, greaterThan(before));
    } finally {
      await playback.close();
      await tester.pump();
    }
  });

  testWidgets('a focus gain does not undo a pause pressed inside the call', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final playback = session(text: '第一句。第二句。');
    try {
      playback.start();
      await tester.pump();
      await event({'type': 'interrupted', 'id': null});
      await tester.pump();
      // 用户在通话里主动按停：挂断不该替他开播。
      await playback.pause();
      await tester.pump();
      await event({'type': 'focus_resume'});
      await tester.pump();
      expect(playback.wantPlay, isFalse);
    } finally {
      await playback.close();
      await tester.pump();
    }
  });

  testWidgets('a focus gain in the background waits for the app', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await AudioPreferences.instance.setBackgroundPlayback(false);
    final playback = session(text: '第一句。第二句。');
    try {
      playback.start();
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await event({'type': 'interrupted', 'id': null});
      await tester.pump();
      // 挂断那一下人还在通话界面：此刻不许出声，回到前台再补。
      await event({'type': 'focus_resume'});
      await tester.pump();
      expect(playback.wantPlay, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(playback.wantPlay, isTrue);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await AudioPreferences.instance.setBackgroundPlayback(true);
      await playback.close();
      await tester.pump();
    }
  });

  test(
    'local books without a loader fail instead of falling back to an API',
    () async {
      final playback = session();
      await expectLater(playback.book.load(1), throwsStateError);
      playback.dispose();
    },
  );

  group('systemTtsSpokenText', () {
    List<ChapterBlock> bodyOf(String text, String title) =>
        ChapterContent.fromPlainText(text).withoutLeadingTitle(title).blocks;

    test('speaks the chapter title before the body', () {
      final spoken = systemTtsSpokenText('第一章', bodyOf('正文。', '第一章'));
      expect(spoken.text, '第一章\n正文。');
      expect(spoken.titleLength, 3);
      expect(systemTtsTitlePrefixLength('第一章', bodyOf('正文。', '第一章')), 4);
    });

    test('a blank title contributes no prefix', () {
      final spoken = systemTtsSpokenText('   ', bodyOf('正文。', '   '));
      expect(spoken.text, '正文。');
      expect(spoken.titleLength, 0);
      expect(systemTtsTitlePrefixLength('   ', bodyOf('正文。', '   ')), 0);
    });

    test('a repeated leading title is not spoken twice', () {
      final blocks = bodyOf('第一章\n第一章\n正文。', '第一章');
      final spoken = systemTtsSpokenText('第一章', blocks);
      expect(spoken.text, '第一章\n正文。');
      expect(spoken.titleLength, 0);
    });

    test('whitespace differences do not duplicate the title', () {
      const blocks = [ChapterParagraph('第 一 章'), ChapterParagraph('正文。')];
      final spoken = systemTtsSpokenText('第一章', blocks);
      expect(spoken.text, '第 一 章\n正文。');
      expect(spoken.titleLength, 0);
    });

    test('a title-only chapter still has speakable text', () {
      final spoken = systemTtsSpokenText('第一章', const []);
      expect(spoken.text, '第一章');
      expect(spoken.titleLength, 3);
      expect(systemTtsTitlePrefixLength('第一章', const []), 0);
    });
  });

  testWidgets('a blank chapter title adds no empty utterance', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final playback = session(text: '第一句。第二句。', chapterTitle: '   ');
    try {
      playback.start();
      await tester.pump();
      expect(spoken().map((c) => (c.arguments as Map)['text']), [
        '第一句。',
        '第二句。',
      ]);
      final first = spoken().first.arguments as Map;
      await event({'type': 'start', 'id': first['id']});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 0, end: 4));
      expect(ListeningSession.instance.spokenTitleLength, 0);
    } finally {
      await playback.close();
      await tester.pump();
    }
  });

  group('sentenceRangeAt', () {
    test('narrows to the sentence under the offset', () {
      const text = '第一句。第二句！第三句？';
      expect(sentenceRangeAt(text, 5, lower: 0, upper: text.length), (
        start: 4,
        end: 8,
      ));
    });

    test('closing marks stay with the sentence they end', () {
      const text = '他说：「走。」然后就走了。';
      // Offsets: 0他 1说 2： 3「 4走 5。 6」 7然 …
      expect(sentenceRangeAt(text, 8, lower: 0, upper: text.length), (
        start: 7,
        end: 13,
      ));
    });

    test('a paragraph break also ends a sentence', () {
      const text = '第一段\n第二段';
      expect(sentenceRangeAt(text, 5, lower: 0, upper: text.length), (
        start: 4,
        end: 7,
      ));
    });

    test('the result never leaves the piece being spoken', () {
      const text = '第一句。第二句。第三句。';
      // Piece [4, 8) is exactly '第二句。'.
      expect(sentenceRangeAt(text, 99, lower: 4, upper: 8), (start: 4, end: 8));
    });

    test('an empty range yields nothing', () {
      expect(sentenceRangeAt('abc', 0, lower: 0, upper: 0), isNull);
    });
  });

  group('nextSentenceRange', () {
    test('walks a chapter one sentence at a time', () {
      const text = '第一句。第二句！还有第三句？';
      var cursor = 0;
      final slices = <String>[];
      for (
        var range = nextSentenceRange(text, cursor, maxLength: 300);
        range != null;
        range = nextSentenceRange(text, cursor, maxLength: 300)
      ) {
        slices.add(text.substring(range.start, range.end));
        cursor = range.end;
      }
      expect(slices, ['第一句。', '第二句！', '还有第三句？']);
    });

    test('a paragraph break closes the utterance and is skipped after it', () {
      const text = '第一段\n\n第二段';
      final first = nextSentenceRange(text, 0, maxLength: 300)!;
      expect(text.substring(first.start, first.end), '第一段\n');
      final second = nextSentenceRange(text, first.end, maxLength: 300)!;
      expect(text.substring(second.start, second.end), '第二段');
    });

    test('a sentence past the engine limit is cut and continued', () {
      final text = '${'甲' * 10}。乙';
      final first = nextSentenceRange(text, 0, maxLength: 4)!;
      expect(first, (start: 0, end: 4));
      expect(text.substring(first.start, first.end), '甲甲甲甲');
    });

    test('nothing left to read yields no utterance', () {
      expect(nextSentenceRange('甲。\n ', 2, maxLength: 300), isNull);
    });
  });

  testWidgets('one utterance per sentence drives the highlight', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final playback = session(
      text: '第一句。第二句。第三句。',
      loader: (_) async => '末章正文。',
    );
    try {
      playback.start();
      await tester.pump();
      // The chapter title is spoken first in its own utterance, then one
      // sentence per utterance drives the highlight.
      expect(spoken().map((c) => (c.arguments as Map)['text']), [
        '第一章\n',
        '第一句。',
      ]);
      expect((spoken().first.arguments as Map)['queue'], isFalse);
      expect((spoken().last.arguments as Map)['queue'], isTrue);
      final title = spoken().first.arguments as Map;
      final second = spoken().last.arguments as Map;
      await event({'type': 'start', 'id': title['id']});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 0, end: 4));
      expect(ListeningSession.instance.spokenTitleLength, 3);
      expect(ListeningSession.instance.sentenceSourceRange, (start: 0, end: 3));
      // The next sentence is already in the engine's queue while the title
      // plays; its callbacks must not move the reader.
      await event({'type': 'range', 'id': second['id'], 'start': 0});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 0, end: 4));
      // `done` alone advances: engines without `onRangeStart` never fire more
      // than this, and the next sentence is already playing when it lands.
      await event({'type': 'done', 'id': title['id']});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 4, end: 8));
      expect(ListeningSession.instance.sentenceSourceRange, (start: 4, end: 8));
      expect(spoken().map((c) => (c.arguments as Map)['text']), [
        '第一章\n',
        '第一句。',
        '第二句。',
      ]);
      await event({'type': 'done', 'id': second['id']});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 8, end: 12));
      expect(spoken().map((c) => (c.arguments as Map)['text']), [
        '第一章\n',
        '第一句。',
        '第二句。',
        '第三句。',
      ]);
      final third = spoken()[2].arguments as Map;
      await event({'type': 'done', 'id': third['id']});
      await tester.pump();
      expect(ListeningSession.instance.sentenceRange, (start: 12, end: 16));
      final lastBody = spoken().last.arguments as Map;
      expect(lastBody['text'], '第三句。');
      await event({'type': 'done', 'id': lastBody['id']});
      await tester.pump();
      expect(playback.index, 1);
      // Auto-next starts the next chapter with its own title.
      expect(spoken().map((c) => (c.arguments as Map)['text']), [
        '第一章\n',
        '第一句。',
        '第二句。',
        '第三句。',
        '第二章\n',
        '末章正文。',
      ]);
      final nextTitle = spoken()[4].arguments as Map;
      final finalChapter = spoken().last.arguments as Map;
      await event({'type': 'done', 'id': nextTitle['id']});
      await tester.pump();
      await event({'type': 'done', 'id': finalChapter['id']});
      await tester.pump();
      expect(playback.completed, isTrue);
      expect(ListeningSession.instance.completed, isTrue);
      expect(ListeningSession.instance.playing, isFalse);
    } finally {
      await playback.close();
      await tester.pump();
    }
  });
}
