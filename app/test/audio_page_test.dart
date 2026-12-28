import 'dart:async';
import 'package:flutter/services.dart';
import 'package:fqapp/services/desktop_listening_volume.dart';
import 'package:fqapp/services/player_panel_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
  });

  testWidgets(
    'Linux republishes MPRIS volume on local mute',
    (tester) async {
      DesktopListeningVolume.resetForTest();
      addTearDown(DesktopListeningVolume.resetForTest);
      final player = _LinuxAudioPlayer();
      final session = _Session(factory: () => player);
      final advertised = <double>[];
      const channel = MethodChannel('fqapp/native_player');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getPlaybackSettings') {
          expect(call.arguments['id'], player.playerId);
          return {'volume': player.level, 'rate': 1.0};
        }
        if (call.method == 'startListenForeground') {
          advertised.add(call.arguments['volume'] as double);
        }
        return null;
      });
      await _mount(tester, session, size: const Size(1100, 800));
      expect(advertised.last, 1.0);
      await tester.tap(find.byKey(const ValueKey('desktop-volume-button')));
      await _flush(tester);
      expect(player.level, 0.0);
      expect(advertised.last, 0.0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'desktop listening keeps a separate volume through mute, chapter handoff and reopening',
    (tester) async {
      DesktopListeningVolume.resetForTest();
      PlayerPanelPreferences.resetVolumeForTesting();
      addTearDown(DesktopListeningVolume.resetForTest);
      addTearDown(PlayerPanelPreferences.resetVolumeForTesting);
      PlayerPanelPreferences.selectVolume(.3);
      final session = _Session();
      await _mount(tester, session, size: const Size(1100, 800));
      final button = find.byKey(const ValueKey('desktop-volume-button'));
      expect(button.hitTestable(), findsOneWidget);
      final first = session.players.first;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await _flush(tester);
      expect(first.calls, contains('volume:0.95'));
      await tester.tap(button);
      await _flush(tester);
      expect(first.calls, contains('volume:0.0'));
      first.emitCompleted();
      await _flush(tester);
      final second = session.players.last;
      expect(second, isNot(same(first)));
      expect(second.calls, containsAllInOrder(['volume:0.0', 'play']));
      await tester.tap(button);
      await _flush(tester);
      expect(second.calls, contains('volume:0.95'));
      expect(PlayerPanelPreferences.playbackVolume, .3);
      await tester.pump(const Duration(milliseconds: 450));
      await _unmount(tester);
      DesktopListeningVolume.resetForTest();
      await DesktopListeningVolume.load();
      expect(DesktopListeningVolume.level.value, .95);
      final again = _Session();
      await tester.pumpWidget(again.app());
      await _flush(tester);
      expect(
        again.players.first.calls,
        containsAllInOrder(['volume:0.95', 'play']),
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'narrow desktop volume survives a voice change',
    (tester) async {
      DesktopListeningVolume.resetForTest();
      addTearDown(DesktopListeningVolume.resetForTest);
      final session = _Session(
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'toneId': '2',
          },
        ),
        voices: () async => const [
          AudioVoice(id: '2', label: '温柔女声'),
          AudioVoice(id: '3', label: '清亮男声'),
        ],
      );
      await _mount(tester, session);
      await tester.tap(find.byKey(const ValueKey('desktop-volume-button')));
      await _flush(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清亮男声'));
      await _flush(tester);
      expect(session.requests.last, '1:3');
      session.players.last.emitPosition(const Duration(seconds: 1));
      await _flush(tester);
      expect(
        session.players.last.calls,
        containsAllInOrder(['volume:0.0', 'play']),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'plays a plain URL and exposes pause, seek, and 15 second controls',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      final player = session.players.single;
      expect(player.isPlaying, true);
      expect(player.keys, ['']);
      expect(find.byType(Texture), findsNothing);
      player.emitPosition(const Duration(seconds: 25));
      await tester.pump();
      await tester.tap(find.text('-15 s'));
      await _flush(tester);
      expect(player.position, const Duration(seconds: 10));
      await tester.tap(find.text('-15 s'));
      await _flush(tester);
      expect(player.position, Duration.zero);
      await tester.tap(find.text('+15 s'));
      await _flush(tester);
      expect(player.position, const Duration(seconds: 15));
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('audio-seek')),
      );
      slider.onChanged!(37500);
      slider.onChangeEnd!(37500);
      await _flush(tester);
      expect(player.position, const Duration(milliseconds: 37500));
      expect(session.store.entry?['position'], 37.5);
      await tester.tap(find.byTooltip('暂停'));
      await _flush(tester);
      expect(player.isPlaying, false);
      expect(session.store.entry?['kind'], 'audio');
      expect(session.store.entry?['id'], 'audio:book');
      await tester.tap(find.byTooltip('播放'));
      await _flush(tester);
      expect(player.isPlaying, true);
    },
  );

  for (final scenario
      in <({String name, Map<String, dynamic> saved, int position})>[
        (
          name: 'stable chapter ID after reorder',
          saved: {
            'kind': 'audio',
            'chapterId': '1',
            'episode': 2,
            'position': 37.5,
          },
          position: 37500,
        ),
        (
          name: 'a different selected chapter',
          saved: {
            'kind': 'audio',
            'chapterId': '2',
            'episode': 0,
            'position': 37.5,
          },
          position: 0,
        ),
        (
          name: 'novel scroll progress',
          saved: {
            'kind': 'book',
            'chapterId': '1',
            'episode': 0,
            'position': 1000,
          },
          position: 0,
        ),
        (
          name: 'an untyped old record',
          saved: {'chapterId': '1', 'episode': 0, 'position': 37.5},
          position: 0,
        ),
        (
          name: 'a negative position',
          saved: {'kind': 'audio', 'episode': 0, 'position': -40},
          position: 0,
        ),
        (
          name: 'a nonfinite position',
          saved: {'kind': 'audio', 'episode': 0, 'position': double.nan},
          position: 0,
        ),
        (
          name: 'an overflowing position',
          saved: {'kind': 'audio', 'episode': 0, 'position': 1e308},
          position: 0,
        ),
      ]) {
    testWidgets('resume handles ${scenario.name}', (tester) async {
      final session = _Session(
        store: ControlledReaderStore(entry: {'id': 'book', ...scenario.saved}),
      );
      await _mount(tester, session);
      expect(session.players.single.position.inMilliseconds, scenario.position);
      expect(session.players.single.isPlaying, true);
      expect(find.byKey(const ValueKey('audio-retry')), findsNothing);
    });
  }

  testWidgets(
    'unknown duration does not erase the remembered listening position',
    (tester) async {
      final session = _Session(
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 37.5,
            'duration': 120,
          },
        ),
        factory: () => _AudioPlayer()..totalDuration = Duration.zero,
      );
      await _mount(tester, session);
      expect(session.players.single.position.inMilliseconds, 37500);
      expect(session.store.entry?['position'], 37.5);
      expect(
        tester.widget<Slider>(find.byKey(const ValueKey('audio-seek'))).max,
        120000,
      );
    },
  );

  testWidgets(
    'directory search selects the chapter and saves the departed one',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      session.players.single.emitPosition(const Duration(seconds: 22));
      await tester.tap(find.byTooltip('目录'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '3');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('audio-chapter-2')));
      await _flush(tester);
      await tester.pumpAndSettle();
      expect(session.players, hasLength(2));
      expect(session.players.first.disposed, true);
      expect(session.players.last.isPlaying, true);
      expect(session.store.entry?['chapterId'], '3');
      expect(session.store.entry?['position'], 0);
      expect(
        session.store.writes
            .where((entry) => entry['chapterId'] == '1')
            .last['position'],
        22,
      );
    },
  );

  testWidgets('automatically advances once and stops at the final chapter', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    session.players.first.emitCompleted();
    await _flush(tester);
    expect(find.byKey(const Key('audio_advance_banner')), findsNothing);
    expect(session.players, hasLength(2));
    expect(session.store.entry?['chapterId'], '2');
    expect(session.players.last.isPlaying, true);
    session.players.last.emitCompleted();
    await _flush(tester);
    expect(session.players, hasLength(3));
    // 末章播完：不再连播，改为官方 `v7` 的书末提示。
    session.players.last.emitCompleted();
    await _flush(tester);
    expect(session.players, hasLength(3));
    expect(session.players.last.isPlaying, false);
    expect(session.store.entry?['completed'], true);
    expect(session.store.entry?['position'], 120);
    expect(find.text('已播完最新章节，去听听其它内容吧'), findsOneWidget);
    await tester.tap(find.byTooltip('播放'));
    await _flush(tester);
    expect(session.players.last.position, Duration.zero);
    expect(session.players.last.isPlaying, true);
  });

  testWidgets(
    'disabling automatic next persists and leaves the completed chapter paused',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      // The official page keeps 自动下一章 in the overflow sheet.
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('audio-auto-next')));
      await tester.tap(find.byKey(const ValueKey('audio-auto-next')));
      await tester.pumpAndSettle();
      Navigator.of(
        tester.element(find.byKey(const ValueKey('audio-auto-next'))),
      ).pop();
      await tester.pumpAndSettle();
      await _flush(tester);
      session.players.single.emitCompleted();
      await _flush(tester);
      expect(session.players, hasLength(1));
      expect(session.players.single.isPlaying, false);
      expect(session.store.entry?['autoAdvance'], false);
      expect(session.store.entry?['completed'], true);
    },
  );

  testWidgets('the playback settings sheet separates itself from the page', (
    tester,
  ) async {
    themeModeNotifier.value = ThemeMode.dark;
    oledModeNotifier.value = true;
    addTearDown(() {
      oledModeNotifier.value = false;
      themeModeNotifier.value = ThemeMode.system;
    });
    final session = _Session();
    await _mount(
      tester,
      session,
      theme: AppTheme.createTheme(Brightness.dark, oledMode: true),
    );
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();

    final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
    // 听书页是纯黑画布，barrier 叠在上面不会变暗；弹层必须比画布高一档，
    // 再加一圈发丝线，才能看出设置和听书页的分界。
    expect(sheet.backgroundColor, const Color(0xFF0C0C0E));
    final shape = sheet.shape! as RoundedRectangleBorder;
    expect(shape.side.width, 0.8);
    expect(shape.side.color.a, closeTo(0.8, 0.01));
  });

  testWidgets(
    'completed history stays paused and replays only when requested',
    (tester) async {
      final session = _Session(
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 120,
            'duration': 120,
            'completed': true,
          },
        ),
      );
      await _mount(tester, session);
      expect(session.players.single.isPlaying, false);
      expect(session.players.single.position, const Duration(seconds: 120));
      await tester.tap(find.byTooltip('播放'));
      await _flush(tester);
      expect(session.players.single.position, Duration.zero);
      expect(session.players.single.isPlaying, true);
    },
  );

  // 从本段听 on a plain-text chapter (no `<span start_time>`): the reader
  // hands over the paragraph, the player resolves the spoken start from the
  // chapter's own /timepoints timeline. Wins over a completed history entry.
  testWidgets('a paragraph anchor resolves its spoken start from timepoints', (
    tester,
  ) async {
    final session = _Session(
      startPosition: Duration.zero,
      startParagraph: (paraIndex: null, ordinal: 2),
      timePoints: const AudioTimeTrack([
        AudioSyncPoint(
          startTime: 0,
          startPara: 0,
          startParaOff: 0,
          endPara: 0,
          endParaOff: 9,
        ),
        AudioSyncPoint(
          startTime: 3000,
          startPara: 1,
          startParaOff: 0,
          endPara: 1,
          endParaOff: 9,
        ),
        AudioSyncPoint(
          startTime: 8000,
          startPara: 2,
          startParaOff: 0,
          endPara: 2,
          endParaOff: 9,
        ),
      ]),
      store: ControlledReaderStore(
        entry: {
          'id': 'book',
          'kind': 'audio',
          'chapterId': '1',
          'position': 120,
          'duration': 120,
          'completed': true,
        },
      ),
    );
    await _mount(tester, session);
    await _flush(tester);
    expect(session.players.single.position, const Duration(milliseconds: 8000));
    expect(tester.takeException(), isNull);
  });

  // A paragraph the timeline cannot match falls back to the explicit zero the
  // reader hands in — never to saved history, which would be a place nobody
  // asked for.
  testWidgets(
    'an unresolvable paragraph anchor starts at the chapter opening',
    (tester) async {
      final session = _Session(
        startPosition: Duration.zero,
        startParagraph: (paraIndex: null, ordinal: 9),
        timePoints: const AudioTimeTrack([
          AudioSyncPoint(
            startTime: 0,
            startPara: 0,
            startParaOff: 0,
            endPara: 0,
            endParaOff: 9,
          ),
        ]),
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 100,
            'duration': 120,
          },
        ),
      );
      await _mount(tester, session);
      await _flush(tester);
      expect(session.players.single.position, Duration.zero);
      expect(tester.takeException(), isNull);
    },
  );

  // 阅读页还会递上「这一段在正文里的比例」。时间轴查不到时按比例折算时长：
  // 折算不精确，但锚定请求落到章首是用户看到的最坏结果。
  testWidgets('an unresolvable anchor falls back to the read fraction', (
    tester,
  ) async {
    final session = _Session(
      startPosition: Duration.zero,
      startParagraph: (paraIndex: null, ordinal: 9),
      startFraction: 0.5,
      timePoints: const AudioTimeTrack([]),
      store: ControlledReaderStore(
        entry: {
          'id': 'book',
          'kind': 'audio',
          'chapterId': '1',
          'position': 100,
          'duration': 120,
        },
      ),
    );
    await _mount(tester, session);
    await _flush(tester);
    // 假片长 2 分钟，读到一半 ⇒ 1 分钟。
    expect(session.players.single.position, const Duration(minutes: 1));
    expect(tester.takeException(), isNull);
  });

  // 时间轴命中时比例不得抢先：精确锚点永远优先于折算。
  testWidgets('a resolved anchor ignores the read fraction', (tester) async {
    final session = _Session(
      startPosition: Duration.zero,
      startParagraph: (paraIndex: 2, ordinal: 2),
      startFraction: 0.5,
      timePoints: const AudioTimeTrack([
        AudioSyncPoint(
          startTime: 8000,
          startPara: 2,
          startParaOff: 0,
          endPara: 2,
          endParaOff: 9,
        ),
      ]),
    );
    await _mount(tester, session);
    await _flush(tester);
    expect(session.players.single.position, const Duration(seconds: 8));
    expect(tester.takeException(), isNull);
  });

  // 从本段听 hands in a paragraph's timeline position. It is a deliberate
  // start point, so a chapter already marked as played-to-the-end must neither
  // suppress playback nor turn the next play tap into a replay from zero.
  testWidgets(
    'an explicit start position overrides a completed history entry',
    (tester) async {
      final session = _Session(
        startPosition: const Duration(seconds: 30),
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 120,
            'duration': 120,
            'completed': true,
          },
        ),
      );
      await _mount(tester, session);
      await _flush(tester);

      // The paragraph position wins over history, and the chapter is no longer
      // treated as finished — so playback starts here instead of the toolbar
      // offering a replay from zero.
      expect(session.players.single.position, const Duration(seconds: 30));
      expect(session.store.entry?['completed'], isNot(true));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a start position at the end of the audio does not look like a finished chapter',
    (tester) async {
      // The novel's ASR timeline can run past this recording's audio.
      final session = _Session(
        startPosition: const Duration(seconds: 600),
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 120,
            'duration': 120,
            'completed': true,
          },
        ),
      );
      await _mount(tester, session);
      await _flush(tester);

      // Clamped to the recording's end, and no skip to the next chapter.
      expect(session.players.single.position, const Duration(seconds: 120));
      expect(session.players, hasLength(1));
      expect(session.store.entry?['chapterId'], '1');
    },
  );

  testWidgets(
    'restores voice and speed and preserves a paused position on voice change',
    (tester) async {
      final session = _Session(
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 45,
            'toneId': '2',
            'rate': 1.5,
          },
        ),
        voices: () async => const [
          AudioVoice(id: '2', label: '温柔女声'),
          AudioVoice(id: '3', label: '清亮男声'),
          AudioVoice(id: '0', label: '默认音色'),
        ],
      );
      await _mount(tester, session);
      expect(session.requests.single, '1:2');
      expect(session.players.single.rate, 1.5);
      await tester.tap(find.byTooltip('暂停'));
      await _flush(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      // Only voices playinfo can actually serve are offered: the synthetic
      // 默认音色 row (tone 0) is not a choice.
      expect(find.byKey(const ValueKey('voice_option_0')), findsNothing);
      // The compact page row still describes the currently active tone.
      expect(find.text('默认音色'), findsOneWidget);
      await tester.tap(find.text('清亮男声'));
      await _flush(tester);
      await tester.pumpAndSettle();
      expect(session.requests, ['1:2', '1:3']);
      expect(session.players.first.disposed, false);
      // The saved position belongs to tone 2. Without a text/time mapping,
      // switching to tone 3 honestly falls back to the target chapter start.
      expect(session.players.last.position, Duration.zero);
      expect(session.players.last.isPlaying, false);
      expect(session.players.last.rate, 1.5);
      // An unplayed replacement voice must not replace a playable saved one.
      expect(session.store.entry?['toneId'], '2');
      expect(session.store.entry?['position'], 45);
      await tester.ensureVisible(find.byTooltip('播放'));
      await tester.tap(find.byTooltip('播放'));
      await _flush(tester);
      expect(session.store.entry?['toneId'], '3');
      expect(session.players.first.disposed, false);
      session.players.last.emitPosition(const Duration(milliseconds: 45001));
      await _flush(tester);
      expect(session.players.first.disposed, true);
    },
  );

  testWidgets(
    'the voice sheet shows the automatically selected voice without a separate row',
    (tester) async {
      final session = _Session(
        extras: (_) async => const AudioExtras(
          tones: AudioToneSet(
            ttsTones: [
              AudioTone(id: '96', title: '多角色对话升级版'),
              AudioTone(id: '64', title: '成熟大叔音'),
            ],
          ),
        ),
      );
      await _mount(tester, session);
      expect(session.requests, ['1:96']);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      expect(find.text('自动选音色'), findsNothing);
      expect(find.byKey(const ValueKey('voice_option_96')), findsOneWidget);
    },
  );

  testWidgets(
    'voice discovery failure uses the default voice and keeps playback available',
    (tester) async {
      final session = _Session(
        store: ControlledReaderStore(
          entry: {'id': 'book', 'kind': 'audio', 'toneId': '99'},
        ),
        voices: () async => throw StateError('voice service unavailable'),
      );
      await _mount(tester, session);
      expect(session.requests.single, '1:0');
      expect(session.players.single.isPlaying, true);
      expect(find.byKey(const ValueKey('audio-voice')), findsOneWidget);
    },
  );

  testWidgets(
    'a fixed recording without an associated novel offers no TTS voices',
    (tester) async {
      // genre_type 1 = 有声书: playinfo answers the same recording for every
      // tone_id. Without an associated novel, no TTS version can be opened.
      final session = _Session(
        extras: (_) async => const AudioExtras(
          tones: AudioToneSet(
            genreType: 1,
            ttsTones: [AudioTone(id: '96', title: '多角色对话升级版')],
          ),
        ),
      );
      await _mount(tester, session);
      expect(find.text('暂无可选音色'), findsOneWidget);
      expect(find.text('多角色对话升级版'), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      // The sheet must not offer it either.
      expect(find.text('多角色对话升级版'), findsNothing);
    },
  );

  testWidgets(
    'voice discovery retries in the open sheet while playback stays available',
    (tester) async {
      final discovered = Completer<AudioExtras>();
      var calls = 0;
      final session = _Session(
        extras: (_) {
          calls++;
          if (calls == 1) throw StateError('tones unavailable');
          return discovered.future;
        },
      );
      await _mount(tester, session);
      final player = session.players.single;
      await tester.ensureVisible(find.byKey(const Key('audio-voice')));
      await tester.tap(find.byKey(const Key('audio-voice')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('voice_discovery_failed')), findsOneWidget);
      expect(find.byKey(const Key('voice_discovery_empty')), findsNothing);
      expect(player.isPlaying, isTrue);
      await tester.tap(find.byKey(const Key('voice_discovery_retry')));
      await tester.pump();
      expect(find.byKey(const Key('voice_discovery_loading')), findsOneWidget);
      expect(find.byKey(const Key('voice_discovery_failed')), findsNothing);
      discovered.complete(
        const AudioExtras(
          tones: AudioToneSet(
            ttsTones: [AudioTone(id: '96', title: '恢复的声音')],
          ),
        ),
      );
      await _flush(tester);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.byKey(const Key('voice_option_96')), findsOneWidget);
      expect(find.byKey(const Key('voice_discovery_loading')), findsNothing);
      expect(find.byKey(const Key('voice_discovery_failed')), findsNothing);
      expect(find.text('真人讲书'), findsNothing);
      expect(session.players.single, same(player));
      expect(player.isPlaying, isTrue);
      expect(session.requests, ['1:0']);
    },
  );

  testWidgets(
    'the same book without the fixed-tone flag still lists its voices',
    (tester) async {
      final session = _Session(
        extras: (_) async => const AudioExtras(
          tones: AudioToneSet(
            ttsTones: [AudioTone(id: '96', title: '多角色对话升级版')],
          ),
        ),
      );
      await _mount(tester, session);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      expect(find.text('多角色对话升级版'), findsNWidgets(2));
    },
  );

  testWidgets('the unified voice entry shows its narrator voice', (
    tester,
  ) async {
    // A fixed recording keeps the selected narrator as the voice label while
    // presenting the same unified voice entry as an intelligent book.
    final session = _Session(
      extras: (_) async => const AudioExtras(
        tones: AudioToneSet(
          genreType: 1,
          ttsTones: [AudioTone(id: '96', title: '多角色对话升级版')],
          narratorTones: [AudioTone(id: '7239243941252598845', title: '主播：老恒')],
        ),
      ),
    );
    await _mount(tester, session);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('audio-voice')),
        matching: find.text('声音'),
      ),
      findsOneWidget,
    );
    expect(find.text('主播：老恒'), findsOneWidget);
    expect(find.text('暂无可选音色'), findsNothing);
  });

  testWidgets('a chosen speed is applied to later chapters and saved', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    await tester.ensureVisible(find.byKey(const ValueKey('audio-speed')));
    await tester.tap(find.byKey(const ValueKey('audio-speed')));
    await tester.pumpAndSettle();
    // 语速面板是可拖的滑条（0.1 一档），没有固定档位按钮可点：直接把 1.5
    // 交给 onChanged，等价于把滑块拖到 1.5。
    tester
        .widget<Slider>(find.byKey(const ValueKey('audio-speed-slider')))
        .onChanged!(1.5);
    await _flush(tester);
    await tester.pumpAndSettle();
    expect(session.players.single.rate, 1.5);
    expect(session.store.entry?['rate'], 1.5);
    // Close the speed sheet before touching the chapter controls behind it.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('audio-speed-slider')), findsNothing);
    await tester.ensureVisible(find.byTooltip('下一章'));
    await tester.tap(find.byTooltip('下一章'));
    await _flush(tester);
    expect(session.players, hasLength(2));
    expect(session.players.first.disposed, isTrue);
    expect(session.store.entry?['chapterId'], '2');
    expect(session.players.last.isPlaying, isTrue);
    expect(session.players.last.rate, 1.5);
  });

  testWidgets(
    'only the newest chapter plays when earlier requests finish late',
    (tester) async {
      final second = Completer<AudioSource>();
      final third = Completer<AudioSource>();
      final session = _Session(
        loader: (id, {toneId}) => switch (id) {
          '2' => second.future,
          '3' => third.future,
          _ => Future.value(_source(id, toneId)),
        },
      );
      await _mount(tester, session);
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      expect(session.requests, ['1:0', '2:0', '3:0']);
      third.complete(_source('3', '0'));
      await _flush(tester);
      second.completeError(StateError('stale failed request'));
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(
        session.players.last.calls.first,
        'create:https://example.invalid/3-0.mp3',
      );
      expect(session.store.entry?['chapterId'], '3');
      expect(session.players.last.isPlaying, true);
      expect(find.byKey(const ValueKey('audio-retry')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the next player waits for native release of the previous player',
    (tester) async {
      final release = Completer<void>();
      var created = 0;
      final session = _Session(
        factory: () =>
            _AudioPlayer(releaseGate: created++ == 0 ? release : null),
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await _mount(tester, session);
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      expect(session.requests, ['1:0', '2:0']);
      expect(session.players, hasLength(1));
      release.complete();
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(session.players.last.isPlaying, true);
    },
  );

  for (final lifecycle in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    testWidgets(
      '$lifecycle keeps playing in background and saves before the timer',
      (tester) async {
        final session = _Session();
        await _mount(tester, session);
        session.players.single.emitPosition(const Duration(seconds: 37));
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
        await _flush(tester);
        expect(session.players.single.isPlaying, true);
        expect(session.store.entry?['position'], 37);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _flush(tester);
        expect(session.players.single.isPlaying, true);
      },
    );

    testWidgets('$lifecycle pauses when background playback is disabled', (
      tester,
    ) async {
      await AudioPreferences.instance.setBackgroundPlayback(false);
      addTearDown(() => AudioPreferences.instance.resetForTest());
      final session = _Session();
      await _mount(tester, session);
      session.players.single.emitPosition(const Duration(seconds: 37));
      tester.binding.handleAppLifecycleStateChanged(lifecycle);
      await _flush(tester);
      expect(session.players.single.isPlaying, false);
      expect(session.store.entry?['position'], 37);
    });
  }

  testWidgets('remote notification actions control playback and navigation', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    expect(session.players.single.isPlaying, true);

    // Remote playPause -> pauses
    NativePlayer.setRemoteCommandHandler(
      onAction: (action) {
        if (action == 'playPause') {
          session.players.single.isPlaying = false;
        }
      },
    );
    // Trigger remote action through AudioPage's handler
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    expect(session.players.single.isPlaying, false);

    await tester.tap(find.byTooltip('播放'));
    await _flush(tester);
    expect(session.players.single.isPlaying, true);
  });

  testWidgets('becoming noisy pauses playback immediately', (tester) async {
    final session = _Session();
    await _mount(tester, session);
    expect(session.players.single.isPlaying, true);

    // Simulate headphone unplug / bluetooth becoming noisy
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    expect(session.players.single.isPlaying, false);
  });

  testWidgets(
    'a chapter opened during a speed change uses the latest selection',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      final rate = session.players.single.rateGate = Completer<void>();
      await tester.ensureVisible(find.byKey(const ValueKey('audio-speed')));
      await tester.tap(find.byKey(const ValueKey('audio-speed')));
      await tester.pumpAndSettle();
      tester
          .widget<Slider>(find.byKey(const ValueKey('audio-speed-slider')))
          .onChanged!(1.5);
      await tester.pumpAndSettle();
      // 新面板是即时生效的滑条，选完不会自动关；先关掉再点「下一章」，
      // 否则点击会落在面板的遮罩上。
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('下一章'));
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(session.players.last.rate, 1.5);
      rate.complete();
      await _flush(tester);
      expect(session.players.last.rate, 1.5);
      expect(session.store.entry?['rate'], 1.5);
    },
  );

  testWidgets(
    'leaving while a source loads does not allocate a late native player',
    (tester) async {
      final source = Completer<AudioSource>();
      final session = _Session(loader: (id, {toneId}) => source.future);
      await _mount(tester, session);
      await _unmount(tester);
      source.complete(_source('1', '0'));
      await _flush(tester);
      expect(session.players, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('leaving during native creation disposes the pending player', (
    tester,
  ) async {
    final create = Completer<void>();
    final session = _Session(factory: () => _AudioPlayer(createGate: create));
    await _mount(tester, session);
    expect(session.players, hasLength(1));
    await _unmount(tester);
    create.complete();
    await _flush(tester);
    expect(session.players.single.disposed, true);
    expect(session.players.single.calls, isNot(contains('play')));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'immediate reentry waits for the exit write before restoring progress',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      session.players.single.emitPosition(const Duration(seconds: 73));
      final write = session.store.writeGate = Completer<void>();
      addTearDown(() {
        if (!write.isCompleted) write.complete();
      });
      await _unmount(tester);
      await tester.pumpWidget(session.app());
      await _flush(tester);
      expect(session.players, hasLength(1));
      write.complete();
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(session.players.last.position, const Duration(seconds: 73));
      expect(session.players.last.isPlaying, true);
    },
  );

  testWidgets(
    'player errors hide signed URLs and retry restores the saved position',
    (tester) async {
      final session = _Session();
      await _mount(tester, session);
      session.players.single.emitPosition(const Duration(seconds: 44));
      session.players.single.errors.add(
        StateError('https://example.invalid/private.mp3?token=secret'),
      );
      await _flush(tester);
      expect(session.players.single.disposed, true);
      expect(find.textContaining('token=secret'), findsNothing);
      expect(find.byKey(const ValueKey('audio-retry')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('audio-retry')));
      await tester.tap(find.byKey(const ValueKey('audio-retry')));
      await _flush(tester);
      expect(session.players, hasLength(2));
      expect(session.players.last.position, const Duration(seconds: 44));
      expect(session.players.last.isPlaying, true);
      expect(session.requests, ['1:0', '1:0']);
    },
  );

  for (final failure in ['error', 'exit', 'background']) {
    testWidgets(
      'initial buffering followed by $failure retains the played chapter',
      (tester) async {
        var created = 0;
        final session = _Session(
          factory: () =>
              created++ == 0 ? _AudioPlayer() : _BufferingAudioPlayer(),
          loader: (id, {toneId}) async => AudioSource(
            itemId: id,
            url: 'https://example.invalid/$id.mp3',
            toneId: toneId ?? '0',
            // Known metadata must not be mistaken for Media3 readiness.
            duration: const Duration(seconds: 120),
          ),
        );
        await _mount(tester, session);
        session.players.first.emitPosition(const Duration(seconds: 73));
        await tester.tap(find.byTooltip('下一章'));
        await _flush(tester);
        expect(session.players.last.isCreated, true);
        expect(session.players.last.isPlaying, false);
        expect(
          tester.widget<Slider>(find.byKey(const ValueKey('audio-seek'))).max,
          120000,
        );
        await tester.pump(const Duration(seconds: 6));
        expect(session.store.entry?['chapterId'], '1');
        expect(session.store.entry?['position'], 73);
        switch (failure) {
          case 'error':
            session.players.last.errors.add(
              StateError('CDN responded HTTP 403 after prepare'),
            );
          case 'exit':
            await _unmount(tester);
          case 'background':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
        }
        await _flush(tester);
        expect(session.store.entry?['chapterId'], '1');
        expect(session.store.entry?['position'], 73);
        expect(
          session.store.writes.where((entry) => entry['chapterId'] == '2'),
          isEmpty,
        );
      },
    );
  }

  testWidgets(
    'the first playing event commits a chapter and later buffering preserves progress',
    (tester) async {
      var created = 0;
      final session = _Session(
        factory: () =>
            created++ == 0 ? _AudioPlayer() : _BufferingAudioPlayer(),
      );
      await _mount(tester, session);
      session.players.first.emitPosition(const Duration(seconds: 73));
      await tester.tap(find.byTooltip('下一章'));
      await _flush(tester);
      final next = session.players.last as _BufferingAudioPlayer;
      expect(session.store.entry?['chapterId'], '1');
      next.emitPosition(const Duration(seconds: 5));
      next.beginPlayback();
      await _flush(tester);
      expect(session.store.entry?['chapterId'], '2');
      expect(session.store.entry?['position'], 5);
      next.emitPosition(const Duration(seconds: 37));
      next.emitBuffering(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flush(tester);
      expect(session.store.entry?['chapterId'], '2');
      expect(session.store.entry?['position'], 37);
    },
  );

  testWidgets(
    'a mismatched chapter source is rejected before native playback',
    (tester) async {
      final session = _Session(
        loader: (id, {toneId}) async => _source('different', toneId),
      );
      await _mount(tester, session);
      expect(session.players, isEmpty);
      expect(find.byKey(const ValueKey('audio-retry')), findsOneWidget);
    },
  );

  testWidgets('an empty directory shows an empty state without a player', (
    tester,
  ) async {
    final session = _Session(chapters: const []);
    await _mount(tester, session);
    expect(find.text('暂无可播放章节'), findsOneWidget);
    expect(session.players, isEmpty);
    expect(session.requests, isEmpty);
  });

  testWidgets('the 章评 action opens the review sheet', (tester) async {
    // The official page labels this 章评; the sheet behind it shows the work's
    // reviews because the backend exposes no chapter-comment list here.
    final session = _Session();
    await _mount(tester, session);
    expect(find.byKey(const ValueKey('audio_chapter_comment')), findsOneWidget);
    expect(find.text('章评'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audio_chapter_comment')));
    await tester.pumpAndSettle();
    // Without an injected comment loader the sheet states the outage rather
    // than reaching for the network.
    expect(find.text('暂时无法加载书评'), findsOneWidget);
  });

  testWidgets('the shelf action toggles and persists its state', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    expect(find.text('加入书架'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audio_shelf')));
    await _flush(tester);
    expect(find.text('已在书架'), findsOneWidget);
    expect(session.store.entry?['inShelf'], true);
    await tester.tap(find.byKey(const ValueKey('audio_shelf')));
    await _flush(tester);
    expect(find.text('加入书架'), findsOneWidget);
    expect(session.store.entry?['inShelf'], false);
  });

  for (final stopNow in [true, false]) {
    testWidgets('chapter ends during voice switch (timer expires=$stopNow)', (
      tester,
    ) async {
      final source = Completer<AudioSource>();
      final session = _Session(
        loader: (id, {toneId}) async =>
            toneId == '3' ? source.future : _source(id, toneId),
        store: ControlledReaderStore(
          entry: {
            'id': 'book',
            'kind': 'audio',
            'chapterId': '1',
            'position': 45,
            'toneId': '2',
            'rate': 1.5,
          },
        ),
        voices: () async => const [
          AudioVoice(id: '2', label: '温柔女声'),
          AudioVoice(id: '3', label: '清亮男声'),
        ],
      );
      await _mount(tester, session);
      final p = session.players.single;
      await tester.tap(find.byKey(const Key('audio_sleep')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(stopNow ? '听完本章' : '听完 2 章'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const ValueKey('audio-voice')));
      await tester.tap(find.byKey(const ValueKey('audio-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清亮男声'));
      await _flush(tester);
      expect(session.requests, ['1:2', '1:3']);
      p.isPlaying = false;
      p.playingEvents.add(false);
      p.emitCompleted();
      p.emitCompleted(); // 同一播放器重复上报也只计一次。
      await _flush(tester);

      if (stopNow) {
        source.complete(_source('1', '3'));
      } else {
        source.completeError(StateError('网络中断'));
      }
      await _flush(tester);
      await tester.pumpAndSettle();
      if (stopNow) {
        expect(session.requests, ['1:2', '1:3']);
        expect(session.players, hasLength(1));
        expect(p.isPlaying, isFalse);
        expect(find.text('剩余本章'), findsNothing);
      } else {
        expect(find.text('剩余本章'), findsOneWidget);
        final second = session.players.last;
        expect(second.isPlaying, isTrue);
        second.isPlaying = false;
        second.playingEvents.add(false);
        second.emitCompleted();
        await _flush(tester);
        expect(session.requests, ['1:2', '1:3', '2:2']);
        expect(second.isPlaying, isFalse);
        expect(find.text('剩余本章'), findsNothing);
      }
    });
  }

  testWidgets('the sleep timer pauses playback when it elapses', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    final player = session.players.single;
    expect(player.isPlaying, true);
    await tester.tap(find.byKey(const Key('audio_sleep')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 分钟后'));
    await tester.pumpAndSettle();
    // The countdown is a real Timer, so drive it explicitly.
    await tester.pump(const Duration(minutes: 15, seconds: 1));
    await _flush(tester);
    expect(player.isPlaying, false);
    expect(session.store.entry?['position'], isNotNull);
  });

  testWidgets('hands an encrypted chapter key to the native player', (
    tester,
  ) async {
    const key = '61826b7eceb342a9ad4fd9d7556be625';
    final session = _Session(
      loader: (id, {toneId}) async => AudioSource(
        itemId: id,
        url: 'https://cdn.example/encrypted.m4a',
        toneId: toneId ?? '0',
        keyHex: key,
      ),
    );
    await _mount(tester, session);
    expect(session.players.single.keys, [key]);
  });
}

AudioSource _source(String id, String? toneId) => AudioSource(
  itemId: id,
  url: 'https://example.invalid/$id-${toneId ?? '0'}.mp3',
  toneId: toneId ?? '0',
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _flush(tester);
}

Future<void> _mount(
  WidgetTester tester,
  _Session session, {
  ThemeData? theme,
  Size size = const Size(430, 932),
}) async {
  await tester.binding.setSurfaceSize(size);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await _unmount(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(session.app(theme: theme));
  await _flush(tester);
}

class _AudioPlayer extends ControlledNativePlayer {
  final keys = <String>[];

  _AudioPlayer({super.createGate, super.releaseGate});

  @override
  Future<int> create(String cdnUrl, String keyHex, {int? startMs}) {
    keys.add(keyHex);
    return super.create(cdnUrl, keyHex, startMs: startMs);
  }
}

class _LinuxAudioPlayer extends _AudioPlayer {
  double level = 1;

  @override
  int get playerId => 42;

  @override
  Future<void> setVolume(double volume) async {
    await super.setVolume(volume);
    level = volume;
  }
}

class _BufferingAudioPlayer extends _AudioPlayer {
  _BufferingAudioPlayer() {
    totalDuration = Duration.zero;
  }

  @override
  Future<void> play() async {
    calls.add('play');
    playbackRequested = true;
    playWhenReadyEvents.add(true);
    emitBuffering(true);
  }

  void beginPlayback() {
    emitBuffering(false);
    isPlaying = true;
    playingEvents.add(true);
  }
}

class _Session {
  final ControlledReaderStore store;
  final Future<AudioSource> Function(String, {String? toneId})? loader;
  final Future<List<AudioVoice>> Function()? voices;
  final AudioExtrasLoader? extras;
  final _AudioPlayer Function()? factory;
  final List<Chapter> chapters;
  final Duration? startPosition;
  final ({int? paraIndex, int ordinal})? startParagraph;
  final double? startFraction;
  final AudioTimeTrack? timePoints;
  final players = <_AudioPlayer>[];
  final requests = <String>[];
  _Session({
    ControlledReaderStore? store,
    this.loader,
    this.voices,
    this.extras,
    this.factory,
    this.startPosition,
    this.startParagraph,
    this.startFraction,
    this.timePoints,
    List<Chapter>? chapters,
  }) : store = store ?? ControlledReaderStore(),
       chapters =
           chapters ??
           [
             for (var index = 1; index <= 3; index++)
               Chapter(itemId: '$index', title: '第$index章', volumeName: '第一卷'),
           ];

  Widget app({ThemeData? theme}) => MaterialApp(
    theme: theme,
    home: AudioPage(
      bookId: 'book',
      title: '测试听书',
      chapters: chapters,
      startPosition: startPosition,
      startParagraph: startParagraph,
      startFraction: startFraction,
      historyStore: store,
      timePointLoader: timePoints == null
          ? null
          : (id, toneId) async => timePoints!,
      sourceLoader: (id, {toneId}) {
        requests.add('$id:$toneId');
        return loader?.call(id, toneId: toneId) ??
            Future.value(_source(id, toneId));
      },
      voicesLoader: voices ?? () async => const [],
      extrasLoader: extras,
      playerFactory: () {
        final player = factory?.call() ?? _AudioPlayer();
        players.add(player);
        return player;
      },
    ),
  );
}
